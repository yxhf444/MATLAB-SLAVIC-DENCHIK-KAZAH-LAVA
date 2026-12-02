classdef ClassSyncTask3 < handle
    properties
        R_ldpc     = 1/2;
        N_ldpc     = 64800;
        K_bch      = 32208;
        N_bch      = 32208 + 192;
        MODCOD     = 4;
        MOD_TYPE   = 'QPSK';
        HAS_PILOTS = true;
        Beta       = 0.35;
        Span       = 10;
        Sps        = 4;

        EsN0_dB_vec = 0.8:0.2:1.6;
        NFrames     = 40;

        PlFrame
        XTx
        Rrc
        NRef
        Es
        MpegBits

        Scenarios
        FER
    end

    methods
        function obj = ClassSyncTask3()
            obj.Scenarios = {
                'STO = 3 + eps = +0.01',  3, +0.01;
                'STO = 3 + eps = +0.02',  3, +0.02;
                'STO = 7 + eps = -0.01',  7, -0.01;
                'STO = 7 + eps = -0.02',  7, -0.02
            };
        end

        function buildTx(obj)
            src = ClassSource();
            obj.MpegBits = src.generateData();

            enc = ClassEncoder();
            dataField = enc.adaptPacketsAndCRC(obj.MpegBits);

            hdr = ClassHeader();
            bbFrame = hdr.createBBFrame(dataField, obj.K_bch);

            scr = ClassScrambler();
            scrambledFrame = scr.scrambleBB(bbFrame);

            g_polys = [ ...
                1 0 0 0 0 0 0 0 0 0 0 1 0 1 1 0 1; 1 0 0 0 0 0 0 0 1 0 1 1 1 0 0 1 1;
                1 0 0 0 0 1 1 1 1 1 0 1 1 1 1 0 1; 1 0 1 0 1 1 0 1 0 0 1 0 1 0 1 0 1;
                1 0 0 0 1 1 1 1 1 0 0 1 0 1 1 1 1; 1 1 1 1 1 0 1 1 1 1 0 1 1 0 1 0 1;
                1 1 0 1 0 1 1 1 1 0 1 1 0 0 1 0 1; 1 0 1 1 1 0 0 1 1 0 1 1 0 1 1 1 1;
                1 0 0 0 0 1 1 1 0 1 0 1 0 0 0 0 1; 1 0 1 1 1 0 1 0 1 1 0 1 0 1 1 1 1;
                1 0 0 1 1 1 0 1 0 0 0 1 0 1 1 0 1; 1 0 0 0 1 1 0 1 0 1 1 1 0 0 0 1 1];
            g_total = g_polys(1, :);
            for i = 2:12
                g_total = obj.gf2_conv_local(g_total, g_polys(i, :));
            end
            msg_padded = [double(scrambledFrame(:)).', zeros(1, 192)];
            [~, parity] = obj.gf2_div_local(msg_padded, g_total);
            bbFrameBch = [double(scrambledFrame(:)).', double(parity(:).')];
            if length(bbFrameBch) < obj.N_bch
                bbFrameBch = [bbFrameBch, zeros(1, obj.N_bch - length(bbFrameBch))];
            else
                bbFrameBch = bbFrameBch(1:obj.N_bch);
            end

            H = dvbs2ldpc(obj.R_ldpc);
            if exist('ldpcEncoderConfig','file') || exist('ldpcEncoderConfig','builtin')
                fecFrame = ldpcEncode(bbFrameBch(:), ldpcEncoderConfig(H)).';
            else
                fecFrame = step(comm.LDPCEncoder(H), bbFrameBch(:)).';
            end

            il = ClassBitInterleaver();
            interleavedBits = il.StepTx(fecFrame);
            bitsI = interleavedBits(1:2:end);
            bitsQ = interleavedBits(2:2:end);
            symI  = (1 - 2*bitsI) / sqrt(2);
            symQ  = (1 - 2*bitsQ) / sqrt(2);
            xFecFrameSymbols = symI + 1j * symQ;

            plh = ClassPLHeader();
            plHeaderSym = plh.Step();

            plf = ClassPLFramer();
            xFecPilots = plf.insertPilots(xFecFrameSymbols, obj.HAS_PILOTS);
            scrambledXFec = scr.scramblePL(xFecPilots);
            obj.PlFrame = [plHeaderSym, scrambledXFec];

            obj.Es  = mean(abs(obj.PlFrame).^2);
            obj.Rrc = rcosdesign(obj.Beta, obj.Span, obj.Sps, 'sqrt');
            obj.XTx = upfirdn(obj.PlFrame(:), obj.Rrc, obj.Sps, 1);
            obj.NRef = obj.Span * obj.Sps;
        end

        function run(obj, doPlot)
            if nargin < 2, doPlot = true; end
            if isempty(obj.XTx), obj.buildTx(); end

            nSc = size(obj.Scenarios,1);
            nPts = numel(obj.EsN0_dB_vec);
            obj.FER = zeros(nSc, nPts);

            sync = ClassSynchronizer();
            sync.Sps  = obj.Sps;
            sync.Span = obj.Span;

            plh = ClassPLHeader();
            refSOF = plh.Step();
            refSOF = refSOF(1:26);

            fprintf('\n===== ЗАДАЧА 3: FER с синхронизацией (STO+CFO) =====\n');
            fprintf('Команда 1: QPSK R=1/2, beta=0.35, pilots on, %d кадров/точку\n', obj.NFrames);
            fprintf('Критерий: принятый BBFRAME == переданному (иначе кадр потерян)\n\n');

            tic;
            for s = 1:nSc
                label   = obj.Scenarios{s,1};
                sto_n0  = obj.Scenarios{s,2};
                cfo_eps = obj.Scenarios{s,3};

                for k = 1:nPts
                    EsN0dB = obj.EsN0_dB_vec(k);
                    N0 = obj.Es / (10^(EsN0dB/10));

                    nErr = 0;
                    for t = 1:obj.NFrames
                        x_ch = obj.apply_sto_cfo_awgn(obj.XTx, sto_n0, cfo_eps, obj.Sps, N0);
                        y_mf = upfirdn(x_ch, obj.Rrc, 1, 1);

                        [nHat, epsHat] = sync.coarseSTOCFO(y_mf, obj.Sps, obj.Span, refSOF);

                        frameLen = numel(obj.PlFrame);
                        [~, yComp] = sync.compensate(y_mf, nHat, 0, obj.Sps, frameLen, obj.Span);
                        idxPil = nHat + 1 + obj.Span*obj.Sps + (0:frameLen-1)*obj.Sps;
                        idxPil = idxPil(idxPil >= 1 & idxPil <= numel(yComp));
                        symsForPilots = yComp(idxPil);

                        [epsRes, phaseRes] = sync.refineCfoPhaseByPilots(symsForPilots, epsHat, 0);
                        epsFine = epsHat + epsRes;

                        N0est = sync.estimateNoiseVarByPilots(symsForPilots, epsRes, phaseRes);

                        rxSym = sync.compensate(y_mf, nHat, epsFine, obj.Sps, frameLen, obj.Span);
                        rxSym = rxSym .* exp(-1j*phaseRes);

                        rx = ClassReceiver();
                        if isempty(N0est) || N0est <= 0
                            N0use = N0;
                        else
                            N0use = N0est;
                        end
                        [recBits, ~, ~] = rx.process(rxSym, obj.MODCOD, ...
                            obj.HAS_PILOTS, obj.N_ldpc, obj.K_bch, N0use);

                        if ~isequal(recBits, obj.MpegBits)
                            nErr = nErr + 1;
                        end
                    end
                    obj.FER(s, k) = nErr / obj.NFrames;
                end
                fprintf('%-25s -> FER: %s\n', label, mat2str(obj.FER(s,:), 3));
            end
            fprintf('\nЗадача 3 заняла %.1f с\n', toc);

            if doPlot
                obj.plotFER();
            end
        end

        function plotFER(obj)
            figure('Name','Задача 3: FER с синхронизацией (STO+CFO)', ...
                   'Position',[100 100 1000 650]);
            styles = {'b-s','b--s','r-^','r--^'};
            hold on;
            for s = 1:size(obj.Scenarios,1)
                semilogy(obj.EsN0_dB_vec, max(obj.FER(s,:), 1/obj.NFrames), ...
                    styles{s}, 'LineWidth', 1.8, 'MarkerSize', 6, 'MarkerFaceColor', 'w');
            end
            hold off; grid on; box on;
            xlabel('E_s/N_0, дБ'); ylabel('FER');
            title('Задача 3: FER при STO+CFO с синхронизацией (QPSK, R=1/2)');
            legend(obj.Scenarios(:,1), 'Location', 'southwest');
            ylim([1/obj.NFrames 1]);
        end
    end

    methods (Access = private)
        function y = apply_sto_cfo_awgn(obj, x, n0, epsilon, sps, N0) %#ok<INUSD>
            x = x(:);
            if n0 ~= round(n0) || n0 < 0
                error('n0 должно быть целым неотрицательным (слайд 7).');
            end
            x_sto = [zeros(n0, 1); x];
            n = (0:length(x_sto)-1).';
            x_cfo = x_sto .* exp(1j * 2 * pi * epsilon * n / sps);
            if N0 > 0
                noise = sqrt(N0/2) * (randn(size(x_cfo)) + 1j*randn(size(x_cfo)));
                y = x_cfo + noise;
            else
                y = x_cfo;
            end
        end

        function c = gf2_conv_local(~, a, b)
            a = double(a); b = double(b);
            c = zeros(1, length(a)+length(b)-1);
            for i = 1:length(a)
                if a(i)
                    c(i:i+length(b)-1) = xor(c(i:i+length(b)-1), b);
                end
            end
        end

        function [q, r] = gf2_div_local(~, a, b)
            a = double(a); b = double(b);
            r = a;
            q = zeros(1, length(a)-length(b)+1);
            for i = 1:length(q)
                if r(i) == 1
                    q(i) = 1;
                    r(i:i+length(b)-1) = xor(r(i:i+length(b)-1), b);
                end
            end
            r = r(end-length(b)+2:end);
        end
    end
end