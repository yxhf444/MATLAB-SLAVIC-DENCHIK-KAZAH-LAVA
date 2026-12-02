classdef ClassSynchronizer < handle
    properties
        Sps  = 4;
        Span = 10;
        StoSearchRange = 0:80;
        CfoSearchRange = -0.05:0.002:0.05;
    end

    methods
        function obj = ClassSynchronizer()
        end

        function [nHat, epsHat] = coarseSTOCFO(obj, y, sps, span, refSOF)
            % Приводим к вектор-строке ОДИНАКОВОЙ ориентации.
            y   = y(:).';
            ref = refSOF(:).';
            Lref = numel(ref);

            corr = zeros(1, numel(obj.StoSearchRange));

            for i = 1:numel(obj.StoSearchRange)
                startIdx = obj.StoSearchRange(i) + 1;   % +1: индексация с 1

                % Окно целиком не влезает — отбрасываем, НЕ обрезаем.
                if startIdx + Lref - 1 > numel(y)
                    corr(i) = -inf;
                    continue;
                end

                seg = y(startIdx : startIdx + Lref - 1);
                % seg и ref теперь гарантированно одной длины и ориентации.
                corr(i) = abs(sum(seg .* conj(ref)));
            end

            [~, idxMax] = max(corr);
            nHat = obj.StoSearchRange(idxMax);

            segBest = y(nHat + 1 : nHat + Lref);
            phase = angle(sum(segBest .* conj(ref)));
            epsHat = phase / (2 * pi * Lref / sps);
            epsHat = max(min(epsHat, 0.05), -0.05);
        end

        function y = compensate(obj, x, nHat, epsHat, sps, frameLen, span)
    % Приводим к столбцу ОДНОЗНАЧНО — иначе строка x столбец n даёт матрицу.
    x = x(:);

    maxStart = numel(x) - (frameLen - 1) * sps;
    if nHat > maxStart
        nHat = maxStart;
    end
    if nHat < 0
        nHat = 0;
    end

    idx = (nHat + 1) + (0:frameLen-1).' * sps;   % столбец
    y = x(idx);                                   % теперь y — столбец

    n = (0:frameLen-1).';                         % столбец
    y = y .* exp(-1j * 2 * pi * epsHat * n / sps);% столбец .* столбец — ок
end

        function [epsRes, phaseRes, nPilots] = refineCfoPhaseByPilots(obj, rxSym, epsCoarse, ~)
            pilotSym = (1 + 1j)/sqrt(2);
            slotLen = 90;
            pilotBlockLen = 36;
            nPilots = 0;
            phaseAcc = 0;
            epsAcc = 0;
            k = 1;

            while k + slotLen - 1 <= numel(rxSym)
                if mod(ceil(k/slotLen), 16) == 0 && k + slotLen + pilotBlockLen - 1 <= numel(rxSym)
                    pil = rxSym(k + slotLen : k + slotLen + pilotBlockLen - 1);
                    nPilots = nPilots + numel(pil);
                    phaseAcc = phaseAcc + sum(angle(pil .* conj(pilotSym)));
                    if numel(pil) > 1
                        dPhase = angle(pil(2:end) .* conj(pil(1:end-1)));
                        epsAcc = epsAcc + mean(dPhase) / (2 * pi / obj.Sps);
                    end
                    k = k + slotLen + pilotBlockLen;
                else
                    k = k + slotLen;
                end
            end

            if nPilots > 0
                phaseRes = phaseAcc / nPilots;
                epsRes = epsAcc / max(nPilots, 1);
            else
                phaseRes = 0;
                epsRes = 0;
            end
        end

        function N0hat = estimateN0FromPilots(obj, rxSym)
            pilotSym = (1 + 1j)/sqrt(2);
            slotLen = 90;
            pilotBlockLen = 36;
            pilotVals = [];
            k = 1;
            while k + slotLen - 1 <= numel(rxSym)
                if mod(ceil(k/slotLen), 16) == 0 && k + slotLen + pilotBlockLen - 1 <= numel(rxSym)
                    pil = rxSym(k + slotLen : k + slotLen + pilotBlockLen - 1);
                    pilotVals = [pilotVals; pil(:)];
                    k = k + slotLen + pilotBlockLen;
                else
                    k = k + slotLen;
                end
            end
            if numel(pilotVals) < 2
                N0hat = [];
                return;
            end
            err = pilotVals - pilotSym;
            N0hat = mean(abs(err).^2);
        end
    end
end
