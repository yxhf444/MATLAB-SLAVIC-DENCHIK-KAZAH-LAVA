classdef ClassSynchronizer < handle
    properties
        Sps        = 4;
        Span       = 10;
        PilotLen   = 36;
        PilotPeriod= 16;
        SlotLen    = 90;
        PilotSym   = (1 + 1j)/sqrt(2);

        StoSearchRange   = -20:20;
        CfoSearchRange   = -0.05:0.001:0.05;
    end

    methods
        function [nHat, epsHat, Cmap, nGrid, epsGrid] = coarseSTOCFO(obj, y, sps, span, refSOF)
            y = y(:).';
            if nargin < 3 || isempty(sps),  sps  = obj.Sps;  end
            if nargin < 4 || isempty(span), span = obj.Span; end

            Lsof = numel(refSOF);
            nGrid   = obj.StoSearchRange;
            epsGrid = obj.CfoSearchRange;

            nMax = numel(y) - (Lsof-1)*sps - 1;
            nGrid = nGrid(nGrid >= 1 & nGrid <= nMax);
            if isempty(nGrid)
                error('coarseSTOCFO: сигнал короче, чем SOF.');
            end

            Cmap = zeros(numel(nGrid), numel(epsGrid));
            m = (0:Lsof-1).';

            for i = 1:numel(nGrid)
                n0 = nGrid(i);
                idx = n0 + m*sps;
                rSym = y(idx + 1);

                for j = 1:numel(epsGrid)
                    e = epsGrid(j);
                    rot = exp(-1j*2*pi*e*m);
                    C = sum( rSym(:) .* conj(refSOF(:)) .* rot );
                    Cmap(i,j) = abs(C);
                end
            end

            [~, lin] = max(Cmap(:));
            [ii, jj] = ind2sub(size(Cmap), lin);

            nHat   = nGrid(ii);
            epsHat = epsGrid(jj);
        end

        function [epsRes, phaseRes, nPilotsUsed, dphi] = refineCfoPhaseByPilots(obj, symbols, epsCoarse, nRef)
            if nargin < 4, nRef = 0; end
            symbols = symbols(:).';

            N  = numel(symbols);
            n  = (0:N-1).';
            y  = symbols(:) .* exp(-1j*2*pi*epsCoarse*n);

            hdrLen   = 90;
            pilotIdx = obj.findPilotIndices(N, hdrLen);

            if numel(pilotIdx) < 2
                epsRes = 0; phaseRes = 0;
                nPilotsUsed = numel(pilotIdx); dphi = 0;
                return;
            end

            phases = angle( y(pilotIdx) .* conj(obj.PilotSym) );

            x = pilotIdx(:) - 1;
            p = polyfit(x, phases(:), 1);
            dphi   = p(1);
            phase0 = p(2);

            epsRes = dphi / (2*pi);
            phaseRes = phase0;
            nPilotsUsed = numel(pilotIdx);
        end

        function N0 = estimateNoiseVarByPilots(obj, symbols, epsRes, phaseRes)
            symbols = symbols(:).';

            N  = numel(symbols);
            n  = (0:N-1).';
            y  = symbols(:) .* exp(-1j*(2*pi*epsRes*n + phaseRes));

            hdrLen   = 90;
            pilotIdx = obj.findPilotIndices(N, hdrLen);
            if numel(pilotIdx) < 2
                N0 = []; return;
            end

            err = y(pilotIdx) - obj.PilotSym;
            N0 = mean(abs(err).^2);
        end

        function [rxSym, yComp] = compensate(obj, y, nHat, epsHat, sps, frameLen, span)
            y = y(:).';
            if nargin < 6 || isempty(span), span = obj.Span; end

            N  = numel(y);
            n  = (0:N-1).';
            yCfo = y(:) .* exp(-1j*2*pi*epsHat*n/sps);

            startIdx = nHat + 1 + span*sps;
            idx = startIdx + (0:frameLen-1)*sps;
            if max(idx) > N || min(idx) < 1
                error('compensate: STO выводит за пределы y.');
            end
            rxSym  = yCfo(idx);
            yComp  = yCfo;
        end
    end

    methods (Access = private)
        function pilotIdx = findPilotIndices(~, N, hdrLen)
            pilotIdx = [];
            idx = hdrLen + 1;
            slotCnt = 0;
            while idx <= N
                if idx + 90 - 1 > N
                    break;
                end
                idx = idx + 90;
                slotCnt = slotCnt + 1;

                if mod(slotCnt, 16) == 0
                    if idx + 36 - 1 <= N
                        pilotIdx = [pilotIdx, idx : idx + 36 - 1]; %#ok<AGROW>
                        idx = idx + 36;
                    else
                        break;
                    end
                end
            end
        end
    end
end