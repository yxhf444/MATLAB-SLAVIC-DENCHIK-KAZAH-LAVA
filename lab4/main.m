clear; clc; close all;

%% ===== Параметры команды 1 =====
R_ldpc   = 1/2;
N_ldpc   = 64800;
K_bch    = 32208;
N_bch    = K_bch + 192;
MODCOD   = 4;
MOD_TYPE = 'QPSK';
HAS_PILOTS = true;
beta = 0.35;
span = 10;
sps  = 4;

num_pkts_in_frame = floor((K_bch - 80) / 1504);
rng(1);

%% ===== Передатчик (ОДИН РАЗ, кешируется в TxCache.mat) =====
if ~exist('TxCache.mat', 'file')
    fprintf('Строю передатчик (один раз)...\n');

    src = ClassSource();
    mpegBits = src.generateData();

    enc = ClassEncoder();
    dataField = enc.adaptPacketsAndCRC(mpegBits);

    hdr = ClassHeader();
    bbFrame = hdr.createBBFrame(dataField, K_bch);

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
        g_total = gf2_conv_local(g_total, g_polys(i, :));
    end

    msg_padded = [double(scrambledFrame(:)).', zeros(1, 192)];
    [~, parity] = gf2_div_local(msg_padded, g_total);

    bbFrameBch = [double(scrambledFrame(:)).', double(parity(:).')];
    if length(bbFrameBch) < N_bch
        bbFrameBch = [bbFrameBch, zeros(1, N_bch - length(bbFrameBch))];
    else
        bbFrameBch = bbFrameBch(1:N_bch);
    end

    H = dvbs2ldpc(R_ldpc);
    if exist('ldpcEncoderConfig', 'file') || exist('ldpcEncoderConfig', 'builtin')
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
    [xFecPilots, pilotFlags] = plf.insertPilots(xFecFrameSymbols, HAS_PILOTS);

    scr2 = ClassScrambler();
    scrambledXFec = scr2.scramblePL(xFecPilots);
    plFrame = [plHeaderSym, scrambledXFec];

    Es = mean(abs(plFrame).^2);
    rrc = rcosdesign(beta, span, sps, 'sqrt');
    XTx = upfirdn(plFrame(:), rrc, sps, 1);
    NRef = span * sps;

    TxCache = struct( ...
        'PlFrame',    plFrame, ...
        'XTx',        XTx, ...
        'Rrc',        rrc, ...
        'NRef',       NRef, ...
        'Es',         Es, ...
        'MpegBits',   mpegBits, ...
        'PilotFlags', pilotFlags);
    save('TxCache.mat', 'TxCache', '-v7.3');
    fprintf('Передатчик сохранён в TxCache.mat (%d символов, %d отсчётов).\n', ...
        numel(plFrame), numel(XTx));
else
    fprintf('Загружаю передатчик из TxCache.mat...\n');
    S = load('TxCache.mat');
    TxCache = S.TxCache;
    plFrame     = TxCache.PlFrame;
    XTx         = TxCache.XTx;
    rrc         = TxCache.Rrc;
    NRef        = TxCache.NRef;
    Es          = TxCache.Es;
    mpegBits    = TxCache.MpegBits;
    pilotFlags  = TxCache.PilotFlags;
end

%% ===== ПУНКТ 1: без шума =====
% N0_clean = Es / 1e4;
% rx = ClassReceiver();
% [recBits, isSuccess, info] = rx.process(plFrame, MODCOD, HAS_PILOTS, N_ldpc, K_bch, N0_clean);
% fprintf('\n===== ПУНКТ 1: без шума =====\n');
% fprintf('Пакетов: %d\n', info.numPackets);
% fprintf('BCH OK: %d\n', info.bchOk);
% fprintf('CRC-8 OK: %d / %d\n', sum(info.crcStatus), numel(info.crcStatus));
% fprintf('Данные совпадают с исходными: %d\n', isequal(recBits, mpegBits));

%% ===== ПУНКТ 2: собственный приёмник при Es/N0 = 10 dB =====
% EsN0dB = 10;
% N0 = Es / (10^(EsN0dB/10));
% noiseSym = sqrt(N0/2) * (randn(size(plFrame)) + 1j*randn(size(plFrame)));
% rxFrameSym = plFrame + noiseSym;
% [myBits, mySuccess, myInfo] = rx.process(rxFrameSym, MODCOD, HAS_PILOTS, N_ldpc, K_bch, N0);
% fprintf('\n===== ПУНКТ 2: Es/N0 = %.1f dB =====\n', EsN0dB);
% fprintf('Собственный приёмник: CRC OK %d / %d, данные == исходные: %d\n', ...
%     sum(myInfo.crcStatus), numel(myInfo.crcStatus), isequal(myBits, mpegBits));

%% ===== ПУНКТ 3: PER(Es/N0) =====
% EsN0_dB_vec = 0.7:0.15:1.3;
% PER = zeros(size(EsN0_dB_vec));
% nFrames = 30;
% tic;
% for k = 1:numel(EsN0_dB_vec)
%     N0k = Es / (10^(EsN0_dB_vec(k)/10));
%     nErr = 0; totPkt = 0;
%     for t = 1:nFrames
%         n = sqrt(N0k/2) * (randn(size(plFrame)) + 1j*randn(size(plFrame)));
%         rxF = plFrame + n;
%         [~, ~, infk] = rx.process(rxF, MODCOD, HAS_PILOTS, N_ldpc, K_bch, N0k);
%         if ~isempty(infk.crcStatus)
%             nErr = nErr + sum(~infk.crcStatus);
%             totPkt = totPkt + numel(infk.crcStatus);
%         else
%             nErr   = nErr   + num_pkts_in_frame;
%             totPkt = totPkt + num_pkts_in_frame;
%         end
%     end
%     PER(k) = nErr / max(totPkt,1);
%     fprintf('Es/N0 = %.2f dB  -> PER = %.3e\n', EsN0_dB_vec(k), PER(k));
% end
% fprintf('ПУНКТ 3 занял %.1f с\n', toc);
% ref_EsN0 = [0.6 0.8 0.9 0.95 1.0 1.05 1.1];
% ref_PER  = [1e-1 1e-2 1e-3 1e-4 1e-5 1e-6 1e-7];
% figure('Name','PER(Es/N0): QPSK R=1/2');
% semilogy(EsN0_dB_vec, max(PER,1e-7), 'bo-', 'LineWidth', 2, 'MarkerSize', 6);
% hold on;
% semilogy(ref_EsN0, ref_PER, 'r--', 'LineWidth', 2);
% grid on; box on;
% xlabel('Es/N0, dB'); ylabel('PER');
% title('PER(Es/N0): QPSK, R=1/2, normal FECFRAME, pilots on');
% legend('Собственный приёмник','DVB-S2 reference','Location','southwest');
% ylim([1e-7 1e-1]); xlim([0.4 1.6]);

%% ===== Доп. графики =====
% rrc = rcosdesign(beta, span, sps, 'sqrt');
% waveformClean = upfirdn(plFrame(:), rrc, sps, 1);
% figure('Name','PLFRAME: constellation', 'Position',[100 100 800 800]);
% plot(real(plFrame), imag(plFrame), 'b.', 'MarkerSize', 10, 'Color', [0.3 0.5 1 0.35]); hold on;
% plot(real(plHeaderSym), imag(plHeaderSym), 'ro', 'MarkerSize', 9, 'LineWidth', 1.5);
% plot(real(scrambledXFec(pilotFlags==1)), imag(scrambledXFec(pilotFlags==1)), 'g+', 'MarkerSize', 11, 'LineWidth', 1.8);
% hold off; grid on; box on; pbaspect([1 1 1]);
% xlim([-1.25 1.25]); ylim([-1.25 1.25]);
% xlabel('I'); ylabel('Q');
% title('PLFRAME constellation (no noise)');
% legend({'XFECFRAME data','PLHEADER (\pi/2-BPSK)','Pilots'}, 'Location','southeastoutside');
% figure('Name','RRC output spectrum');
% Nfft = 4096;
% S = fftshift(fft(waveformClean, Nfft));
% f = (-Nfft/2 : Nfft/2-1) * (sps / Nfft);
% plot(f, 10*log10(abs(S).^2 / max(abs(S).^2) + eps));
% grid on; xlim([-2 2]); ylim([-80 5]);
% xlabel('f / (1/T)'); ylabel('Normalized PSD, dB');
% title(sprintf('PLFRAME spectrum after RRC, beta = %.2f', beta));

%% ===== ЛР4, Задача 1: STO + CFO (демонстрация) =====
% EsN0dB_ch = 10;
% N0_ch     = Es / (10^(EsN0dB_ch/10));
% sto_n0    = 3;
% cfo_eps   = 0.02;
% x_tx = upfirdn(plFrame(:), rrc, sps, 1);
% x_rx = apply_sto_cfo_awgn(x_tx, sto_n0, cfo_eps, sps, N0_ch);
% y_mf = upfirdn(x_rx, rrc, 1, 1);
% n_ref = span * sps;
% fprintf('\n===== ЛР4, ЗАДАЧА 1: STO + CFO =====\n');
% fprintf('STO = %d отсчётов (%.2f символа), CFO: eps = %.3f\n', sto_n0, sto_n0/sps, cfo_eps);
% nSym = length(plFrame);
% idx_ideal = (n_ref + sto_n0) + (0:nSym-1) * sps + 1;
% y_ideal = y_mf(idx_ideal);
% y_clean = upfirdn(apply_sto_cfo_awgn(x_tx, 0, 0, sps, 0), rrc, 1, 1);
% y_clean = y_clean(n_ref + (0:nSym-1) * sps + 1);
% y_cfo   = upfirdn(apply_sto_cfo_awgn(x_tx, sto_n0, cfo_eps, sps, 0), rrc, 1, 1);
% y_cfo   = y_cfo(idx_ideal);
% figure('Name','ЛР4: влияние STO и CFO', 'Position',[100 100 1200 400]);
% subplot(1,3,1); plot(real(y_clean), imag(y_clean), 'b.', 'MarkerSize', 6);
% grid on; axis equal; xlim([-1.5 1.5]); ylim([-1.5 1.5]); xlabel('I'); ylabel('Q'); title('Без расстроек');
% subplot(1,3,2); plot(real(y_cfo), imag(y_cfo), 'r.', 'MarkerSize', 6);
% grid on; axis equal; xlim([-1.5 1.5]); ylim([-1.5 1.5]); xlabel('I'); ylabel('Q');
% title(sprintf('STO = %d, eps = %.2f', sto_n0, cfo_eps));
% subplot(1,3,3); plot(real(y_ideal), imag(y_ideal), 'k.', 'MarkerSize', 4);
% grid on; axis equal; xlim([-1.5 1.5]); ylim([-1.5 1.5]); xlabel('I'); ylabel('Q');
% title(sprintf('STO + CFO + АБГШ, Es/N0 = %d дБ', EsN0dB_ch));

%% ===== ЛР4, Задача 2: STO + CFO -> FER без синхронизации =====
% task2 = ClassSyncTask2();
% task2.run(true);

%% ===== ЛР4, Задача 3: синхронизация STO+CFO =====
% task3 = ClassSyncTask3();
% task3.Scenarios = {
%     'STO = 3 + eps = +0.01',  3, +0.01;
%     'STO = 3 + eps = +0.02',  3, +0.02;
%     'STO = 7 + eps = -0.01',  7, -0.01;
%     'STO = 7 + eps = -0.02',  7, -0.02
% };
% task3.run(true);

%% ===== ЛР4, Задача 4: точность оценок + FER с синхронизацией =====
task4 = ClassSyncTask4();
task4.Scenarios = {
    'STO = 3 + eps = +0.01',  3, +0.01;
    'STO = 3 + eps = +0.02',  3, +0.02;
    'STO = 7 + eps = -0.01',  7, -0.01;
    'STO = 7 + eps = -0.02',  7, -0.02
};

task4.PlFrame      = TxCache.PlFrame;
task4.XTx          = TxCache.XTx;
task4.Rrc          = TxCache.Rrc;
task4.NRef         = TxCache.NRef;
task4.Es           = TxCache.Es;
task4.MpegBits     = TxCache.MpegBits;
task4.PilotFlags   = TxCache.PilotFlags;

task4.StoSearchRange = 0:80;
task4.CfoSearchRange = -0.05:0.001:0.05;

task4.runAccuracy();
task4.runFER(true);

%% ===== Локальные функции =====
function y = apply_sto_cfo_awgn(x, n0, epsilon, sps, N0)
    x = x(:);
    if n0 ~= round(n0) || n0 < 0
        error('apply_sto_cfo_awgn: n0 должно быть целым неотрицательным.');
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

function c = gf2_conv_local(a, b)
    a = double(a); b = double(b);
    c = zeros(1, length(a)+length(b)-1);
    for i = 1:length(a)
        if a(i)
            c(i:i+length(b)-1) = xor(c(i:i+length(b)-1), b);
        end
    end
end

function [q, r] = gf2_div_local(a, b)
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
