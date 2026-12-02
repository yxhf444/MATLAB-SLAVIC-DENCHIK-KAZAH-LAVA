classdef ClassScrambler < handle
    properties
        % Состояние LFSR: 15 бит, старший бит слева (индекс 1).
        % Seed по стандарту DVB-S2: 100101010000000.
        LfsrState = [1 0 0 1 0 1 0 1 0 0 0 0 0 0 0];
    end

    methods
        function obj = ClassScrambler()
            obj.resetLfsr();
        end

        function resetLfsr(obj)
            obj.LfsrState = [1 0 0 1 0 1 0 1 0 0 0 0 0 0 0];
        end

        % ---------- BB-скремблер (до BCH/LDPC) ----------
        function out = scrambleBB(obj, in)
            obj.resetLfsr();
            out = obj.xorWithLfsr(in);
        end

        function out = descrambleBB(obj, in)
            obj.resetLfsr();
            out = obj.xorWithLfsr(in);
        end

        % ---------- PL-скремблер (после вставки пилотов) ----------
        function out = scramblePL(obj, in)
            obj.resetLfsr();
            out = obj.xorWithLfsr(in);
        end

        function out = descramblePL(obj, in)
            % КРИТИЧНО: сброс на начало КАЖДОГО PL-кадра.
            % Без этого второй кадр даёт совпадение ~0.5.
            obj.resetLfsr();
            out = obj.xorWithLfsr(in);
        end
    end

    methods (Access = private)
        function out = xorWithLfsr(obj, in)
            in = double(in(:)).';
            out = zeros(1, numel(in));
            for k = 1:numel(in)
                % Обратная связь: xor(14-й, 15-й бит) -> полином 1 + x^14 + x^15
                fb = xor(obj.LfsrState(14), obj.LfsrState(15));
                out(k) = xor(in(k), fb);
                % Сдвиг: теряем старший, новый бит — в младший
                obj.LfsrState = [obj.LfsrState(2:end), fb];
            end
        end
    end
end
