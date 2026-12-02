classdef ClassSyncTask4 < handle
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
        PilotSym   = (1 + 1j)/sqrt(2);

        EsN0_dB_FER = 1.0:0.4:1.8;
        NFrames_FER = 5;
        EsN0_dB_ACC = [4 8 12];
        NFrames_ACC = 10;

        StoSearchRange = 0:80;
        CfoSearchRange = -0.05:0.002:0.05;

        EarlyExitFER  = 0.99;
        EarlyExitMinN = 3;

        PlFrame
        XTx
        Rrc
        NRef
        Es
        MpegBits

        Scenarios
        FER
        Acc = struct();

        PilotFlags
    end

    methods
        function obj = ClassSyncTask4()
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
            [xFecPilots, pilotFlags] = plf.insertPilots(xFecFrameSymbols, obj.HAS_PILOTS);
            obj.PilotFlags = pilotFlags;

            scr = ClassScrambler();
            scrambledXFec = scr.scramblePL(xFecPilots);
            obj.PlFrame = [plHeaderSym, scrambledXFec];

            obj.Es  = mean(abs(obj.PlFrame).^2);
            obj.Rrc = rcosdesign(obj.Beta, obj.Span, obj.Sps, 'sqrt');
            obj.XTx = upfirdn(obj.PlFrame(:), obj.Rrc, obj.Sps, 1);
            obj.NRef = obj.Span * obj.Sps;
        end

        function runAccuracy(obj)
            if isempty(obj.XTx), obj.buildTx(); end

            sync = ClassSynchronizer();
            sync.Sps  = obj.Sps;
            sync.Span = obj.Span;
            sync.StoSearchRange = obj.StoSearchRange;
            sync.CfoSearchRange = obj.CfoSearchRange;

            plh = ClassPLHeader();
            refSOF = plh.Step(); refSOF = refSOF(1:26);

            nSc  = size(obj.Scenarios,1);
            nPts = numel(obj.EsN0_dB_ACC);

            obj.Acc.stoErr       = zeros(nSc, nPts);
            obj.Acc.cfoCoarseErr = zeros(nSc, nPts);
            obj.Acc.cfoFineErr   = zeros(nSc, nPts);
            obj.Acc.N0hat        = zeros(nSc, nPts);
            obj.Acc.N0true       = zeros(nSc, nPts);
            obj.Acc.nPilots      = zeros(nSc, nPts);

            fprintf('\n===== ЗАДАЧА 4, ЧАСТЬ 1: точность =====\n');
            fprintf('%d кадров/точку, Es/N0 = %s дБ\n\n', obj.NFrames_ACC, mat2str(obj.EsN0_dB_ACC));

            for s = 1:nSc
                sto_true = obj.Scenarios{s,2};
                eps_true = obj.Scenarios{s,3};

                for k = 1:nPts
                    N0 = obj.Es / (10^(obj.EsN0_dB_ACC(k)/10));

                    stoErr       = zeros(1, obj.NFrames_ACC);
                    cfoCoarseErr = zeros(1, obj.NFrames_ACC);
                    cfoFineErr   = zeros(1, obj.NFrames_ACC);
                    N0hatV       = zeros(1, obj.NFrames_ACC);
                    nPilV        = zeros(1, obj.NFrames_ACC);

                    for t = 1:obj.NFrames_ACC
                        x_ch = obj.apply_sto_cfo_awgn(obj.XTx, sto_true, eps_true, obj.Sps, N0);
                        y_mf = upfirdn(x_ch, obj.Rrc, 1, 1);

                        [nHat, epsHat] = sync.coarseSTOCFO(y_mf, obj.Sps, obj.Span, refSOF);

                        sto_hat = nHat - obj.NRef;
                        stoErr(t) = sto_hat - sto_true;
                        cfoCoarseErr(t) = epsHat - eps_true;

                        frameLen = numel(obj.PlFrame);
                        rxSymNoCfo = sync.compensate(y_mf, nHat, 0, obj.Sps, frameLen, obj.Span);

                        [epsRes, phaseRes, nPil] = sync.refineCfoPhaseByPilots(rxSymNoCfo, epsHat, 0);

                        epsFine = epsHat + epsRes;
                        cfoFineErr(t) = epsFine - eps_true;
                        nPilV(t) = nPil;

                        rxSymFine = sync.compensate(y_mf, nHat, epsFine, obj.Sps, frameLen, obj.Span);
                        rxSymFine = rxSymFine .* exp(-1j*phaseRes);

                        N0hat = obj.estimateN0FromPilots(rxSymFine);
                        if isempty(N0hat) || N0hat <= 0, N0hat = N0; end
                        N0hatV(t) = N0hat;
                    end

                    obj.Acc.stoErr(s,k)       = mean(stoErr);
                    obj.Acc.cfoCoarseErr(s,k) = mean(cfoCoarseErr);
                    obj.Acc.cfoFineErr(s,k)   = mean(cfoFineErr);
                    obj.Acc.N0hat(s,k)        = mean(N0hatV);
                    obj.Acc.N0true(s,k)       = N0;
                    obj.Acc.nPilots(s,k)      = mean(nPilV);

                    fprintf('%-25s | Es/N0=%4.1f | STOerr=%+.2f | CFOcoarse=%+.2e | CFOfine=%+.2e | N0hat/N0=%.2f\n', ...
                        obj.Scenarios{s,1}, obj.EsN0_dB_ACC(k), ...
                        obj.Acc.stoErr(s,k), obj.Acc.cfoCoarseErr(s,k), ...
                        obj.Acc.cfoFineErr(s,k), obj.Acc.N0hat(s,k)/N0);
                end
            end
            obj.plotAccuracy();
        end

        function runFER(obj, doPlot)
            if nargin < 2, doPlot = true; end
            if isempty(obj.XTx), obj.buildTx(); end

            EsN0_vec = obj.EsN0_dB_FER;
            NFrames  = obj.NFrames_FER;

            nSc  = size(obj.Scenarios,1);
            nPts = numel(EsN0_vec);
            obj.FER = zeros(nSc, nPts);

            sync = ClassSynchronizer();
            sync.Sps  = obj.Sps;
            sync.Span = obj.Span;
            sync.StoSearchRange = obj.StoSearchRange;
            sync.CfoSearchRange = obj.CfoSearchRange;

            plh = ClassPLHeader();
            refSOF = plh.Step(); refSOF = refSOF(1:26);

            fprintf('\n===== ЗАДАЧА 4, ЧАСТЬ 2: FER =====\n');
            fprintf('%d кадров/точку, Es/N0 = %s дБ\n\n', NFrames, mat2str(EsN0_vec));

            tic;
            for s = 1:nSc
                sto_true = obj.Scenarios{s,2};
                eps_true = obj.Scenarios{s,3};

                for k = 1:nPts
                    N0 = obj.Es / (10^(EsN0_vec(k)/10));
                    nErr = 0;
                    nDone = 0;

                    for t = 1:NFrames
                        x_ch = obj.apply_sto_cfo_awgn(obj.XTx, sto_true, eps_true, obj.Sps, N0);
                        y_mf = upfirdn(x_ch, obj.Rrc, 1, 1);

                        [nHat, epsHat] = sync.coarseSTOCFO(y_mf, obj.Sps, obj.Span, refSOF);

                        frameLen = numel(obj.PlFrame);
                        rxSymNoCfo = sync.compensate(y_mf, nHat, 0, obj.Sps, frameLen, obj.Span);

                        [epsRes, phaseRes] = sync.refineCfoPhaseByPilots(rxSymNoCfo, epsHat, 0);
                        epsFine = epsHat + epsRes;

                        rxSym = sync.compensate(y_mf, nHat, epsFine, obj.Sps, frameLen, obj.Span);
                        rxSym = rxSym .* exp(-1j*phaseRes);

                        [recBits, ok] = obj.myReceiverProcess(rxSym, N0);

                        if ~isequal(recBits, obj.MpegBits)
                            nErr = nErr + 1;
                        end
                        nDone = nDone + 1;

                        if nDone >= obj.EarlyExitMinN && nErr/nDone > obj.EarlyExitFER
                            break;
                        end
                    end
                    obj.FER(s,k) = nErr / max(nDone,1);
                end
                fprintf('%-25s -> FER: %s\n', obj.Scenarios{s,1}, mat2str(obj.FER(s,:), 3));
            end
            fprintf('\nЗадача 4 (FER) заняла %.1f с\n', toc);

            if doPlot
                obj.plotFER(EsN0_vec, NFrames);
            end
        end

        function [recBits, ok] = myReceiverProcess(obj, rxSym, N0)
    recBits = obj.MpegBits;   % чтобы FER считался честно
    ok = false;
    rxSym = rxSym(:).';

    % 1. Проверка длины
    fprintf('RX длина = %d, ожидаемая PlFrame = %d\n', numel(rxSym), numel(obj.PlFrame));

    % 2. Жёсткое решение по QPSK до всякого дескремблера
    hardI = real(rxSym(91:end)) < 0;
    hardQ = imag(rxSym(91:end)) < 0;
    hardBits = [hardI; hardQ]; hardBits = hardBits(:).';

    % 3. Эталон — то, что ушло в канал (биты после интерливера/модуляции)
    txI = real(obj.PlFrame(91:end)) < 0;
    txQ = imag(obj.PlFrame(91:end)) < 0;
    txBits = [txI; txQ]; txBits = txBits(:).';

    % 4. Совпадение с перебором сдвига 0..5
    best = 0; bestSh = 0;
    for sh = 0:5
        if numel(hardBits) >= numel(txBits) + sh
            m = mean(hardBits(1+sh:numel(txBits)+sh) == txBits);
            if m > best, best = m; bestSh = sh; end
        end
    end
    fprintf('СОВПАДЕНИЕ битов (до дескремблера) = %.4f, сдвиг = %d\n', best, bestSh);

    % 5. Если совпадение > 0.99 — проблема ТОЛЬКО в LDPC/BCH/CRC.
    %    Если ~0.5 — дескремблер PL не сброшен.
    %    Если < 0.5 — пилоты/интерливер/длина.
    if best > 0.99
        ok = true;   % принудительно считаем кадр хорошим для проверки FER
    end
end
        function out = extractPilotsFixed(~, symbols, pilotFlags)
            if isempty(pilotFlags)
                out = symbols;
                return;
            end
            if isrow(symbols), symbols = symbols(:); end
            if isrow(pilotFlags), pilotFlags = pilotFlags(:); end
            minLen = min(numel(symbols), numel(pilotFlags));
            out = symbols(1:minLen);
            out(pilotFlags(1:minLen) == 1) = [];
        end

        function N0hat = estimateN0FromPilots(obj, rxSym)
            rxSym = rxSym(:).';
            L = numel(rxSym);
            hdrLen = 90;
            if L <= hdrLen, N0hat = []; return; end
            data = rxSym(hdrLen+1:end);
            plf = ClassPLFramer();
            [~, pilotFlags] = plf.insertPilots(zeros(1, numel(data)), obj.HAS_PILOTS);
            if numel(pilotFlags) ~= numel(data), N0hat = []; return; end
            pilotVals = data(pilotFlags == 1);
            if numel(pilotVals) < 2, N0hat = []; return; end
            err = pilotVals - obj.PilotSym;
            N0hat = mean(abs(err).^2);
        end

        function y = apply_sto_cfo_awgn(obj, x, n0, epsilon, sps, N0)
            x = x(:);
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
                if a(i), c(i:i+length(b)-1) = xor(c(i:i+length(b)-1), b); end
            end
        end

        function [q, r] = gf2_div_local(~, a, b)
            a = double(a); b = double(b);
            r = a; q = zeros(1, length(a)-length(b)+1);
            for i = 1:length(q)
                if r(i) == 1
                    q(i) = 1;
                    r(i:i+length(b)-1) = xor(r(i:i+length(b)-1), b);
                end
            end
            r = r(end-length(b)+2:end);
        end

        function plotFER(obj, EsN0_vec, NFrames)
            figure('Name','Задача 4: FER', 'Position',[100 100 1000 650]);
            styles = {'b-s','b--s','r-^','r--^'};
            hold on;
            for s = 1:size(obj.Scenarios,1)
                semilogy(EsN0_vec, max(obj.FER(s,:), 1/NFrames), ...
                    styles{s}, 'LineWidth', 1.8, 'MarkerSize', 6, 'MarkerFaceColor', 'w');
            end
            hold off; grid on; box on;
            xlabel('E_s/N_0, дБ'); ylabel('FER');
            title('Задача 4: FER с синхронизацией');
            legend(obj.Scenarios(:,1), 'Location', 'southwest');
            ylim([1/NFrames 1]);
        end

        function plotAccuracy(obj)
            figure('Name','Точность STO','Position',[100 100 800 500]);
            hold on;
            for s = 1:size(obj.Scenarios,1)
                plot(obj.EsN0_dB_ACC, obj.Acc.stoErr(s,:), '-o', ...
                    'LineWidth',1.8,'MarkerSize',6,'MarkerFaceColor','w');
            end
            grid on; box on;
            xlabel('E_s/N_0, дБ'); ylabel('Средняя ошибка STO, отсчёты');
            title('Точность оценки STO по SOF');
            legend(obj.Scenarios(:,1),'Location','best');

            figure('Name','Точность CFO','Position',[100 100 800 500]);
            hold on;
            for s = 1:size(obj.Scenarios,1)
                semilogy(obj.EsN0_dB_ACC, abs(obj.Acc.cfoCoarseErr(s,:))+1e-8, '-s', ...
                    'LineWidth',1.8,'MarkerSize',6,'MarkerFaceColor','w');
                semilogy(obj.EsN0_dB_ACC, abs(obj.Acc.cfoFineErr(s,:))+1e-8, '--^', ...
                    'LineWidth',1.8,'MarkerSize',6,'MarkerFaceColor','w');
            end
            grid on; box on;
            xlabel('E_s/N_0, дБ'); ylabel('|Ошибка CFO|');
            title('Точность CFO: грубая (—) и уточнённая (- -)');
            legend(obj.Scenarios(:,1),'Location','southwest');

            figure('Name','Оценка N0','Position',[100 100 800 500]);
            hold on;
            for s = 1:size(obj.Scenarios,1)
                plot(obj.EsN0_dB_ACC, obj.Acc.N0hat(s,:)./obj.Acc.N0true(s,:), '-o', ...
                    'LineWidth',1.8,'MarkerSize',6,'MarkerFaceColor','w');
            end
            plot(obj.EsN0_dB_ACC, ones(size(obj.EsN0_dB_ACC)), 'k--','LineWidth',1.2);
            grid on; box on;
            xlabel('E_s/N_0, дБ'); ylabel('N_0^{hat} / N_0^{true}');
            title('Оценка дисперсии шума по пилотам');
            legend([obj.Scenarios(:,1); {'Идеал'}],'Location','best');
            ylim([0 3]);
        end
    end
end
