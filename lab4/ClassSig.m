classdef ClassSig < handle
    properties (SetAccess = private)
        isTransparent;
        LogLanguage;
        Sps;
        RRC;
        SofReference;
        StartSamples;
        CFOGrid;
        Sof;
        CfoWipeoff;
        PilotIndices;
        DataIndices;
        Descrambler;
    end

    methods
        function obj = ClassSig(Params, LogLanguage)
            Sig = Params.Sig;
            obj.isTransparent = Sig.isTransparent;
            obj.LogLanguage = LogLanguage;

            if ~isfield(Sig, 'SyncEnabled') || ~Sig.SyncEnabled
                return
            end
            if obj.isTransparent
                error('Set Sig.isTransparent = false to enable synchronization.');
            end

            validateattributes(Sig.Sps, {'numeric'}, ...
                {'scalar', 'integer', '>=', 2});
            validateattributes(Sig.STORange, {'numeric'}, ...
                {'real', 'finite', 'integer', 'numel', 2, 'nondecreasing'});
            validateattributes(Sig.CFOGrid, {'numeric'}, ...
                {'real', 'finite', 'vector', 'nonempty', '>=', -0.5, '<', 0.5});

            obj.Sps = double(Sig.Sps);
            obj.RRC = RRCTaps(double(Sig.Rolloff), double(Sig.RRCSpan), obj.Sps);
            % Суммарная задержка передающего и приёмного RRC.
            obj.SofReference = numel(obj.RRC);
            obj.StartSamples = obj.SofReference + ...
                (Sig.STORange(1):Sig.STORange(2)).';
            obj.CFOGrid = Sig.CFOGrid(:).';

            % 26 бит SOF в порядке передачи, начиная со старшего бита.
            SofBits = dec2bin(hex2dec('18D2E82'), 26).' - '0';
            Rotation = repmat([1; 1i], 13, 1) * (1 + 1i) / sqrt(2);
            obj.Sof = (1 - 2*SofBits) .* Rotation;
            m = (0:numel(obj.Sof)-1).';
            obj.CfoWipeoff = exp(-1i*2*pi * m * obj.CFOGrid);

            % 32APSK, normal FECFRAME, pilots on (команда 8).
            NumSlots = 64800 / (5*90);
            NumPilots = floor((NumSlots-1)/16);
            HeaderLength = 90;
            PilotLength = 36;
            PilotStep = 16*90 + PilotLength;
            FirstPilot = HeaderLength + 16*90 + 1;
            obj.PilotIndices = (FirstPilot:FirstPilot+PilotLength-1).' + ...
                (0:NumPilots-1)*PilotStep;
            NumSymbols = HeaderLength + NumSlots*90 + NumPilots*PilotLength;
            obj.DataIndices = setdiff((HeaderLength+1:NumSymbols).', ...
                obj.PilotIndices(:));
            obj.Descrambler = [ones(HeaderLength,1); ...
                PLDescrambler(NumSymbols-HeaderLength)];
        end

        function OutData = StepTx(obj, InData)
            if obj.isTransparent
                OutData = InData;
                return
            end

            % Здесь должна быть процедура формирования сигнала
            OutData = InData;
        end

        function [OutData, Sync] = StepRx(obj, InData)
            Sync = [];
            if isempty(obj.Sof)
                OutData = InData;
                return
            end

            y = conv(InData(:), obj.RRC);
            NumSymbols = numel(obj.Descrambler);
            LastStart = numel(y) - (NumSymbols-1)*obj.Sps;
            Starts = obj.StartSamples(obj.StartSamples >= 1 & ...
                obj.StartSamples <= LastStart);
            if isempty(Starts)
                error('The input must contain one complete team 8 PLFRAME.');
            end

            % Двумерная корреляция по стартовому отсчёту и пробной CFO.
            m = 0:numel(obj.Sof)-1;
            Samples = y(Starts + m*obj.Sps);
            C = (Samples .* conj(obj.Sof.')) * obj.CfoWipeoff;
            [~, Peak] = max(abs(C(:)));
            [TimeBin, FreqBin] = ind2sub(size(C), Peak);
            Sync.SofIndex = Starts(TimeBin);
            Sync.STO = Sync.SofIndex - obj.SofReference;
            Sync.CFOCoarse = obj.CFOGrid(FreqBin);
            Sync.PhaseSOF = angle(C(Peak));

            m = (0:NumSymbols-1).';
            Symbols = y(Sync.SofIndex + m*obj.Sps) .* ...
                exp(-1i*(2*pi*Sync.CFOCoarse*m + Sync.PhaseSOF));
            Symbols = Symbols .* obj.Descrambler;

            % Соседние пилоты перемножаем только внутри каждого блока.
            Pilots = Symbols(obj.PilotIndices);
            Q = Pilots(2:end,:) .* conj(Pilots(1:end-1,:));
            Sync.CFOResidual = angle(mean(Q(:))) / (2*pi);
            Sync.CFO = Sync.CFOCoarse + Sync.CFOResidual;
            Symbols = Symbols .* exp(-1i*2*pi*Sync.CFOResidual*m);

            Pilots = Symbols(obj.PilotIndices(:));
            PilotMean = mean(Pilots);
            Sync.PhasePilot = angle(PilotMean * exp(-1i*pi/4));
            Sync.Variance = sum(abs(Pilots - PilotMean).^2) / (numel(Pilots)-1);
            OutData = Symbols(obj.DataIndices) * exp(-1i*Sync.PhasePilot);
        end
    end
end

function h = RRCTaps(Beta, Span, Sps)
    validateattributes(Beta, {'double'}, {'real', 'finite', 'scalar', '>=', 0, '<=', 1});
    validateattributes(Span, {'double'}, {'scalar', 'integer', 'positive'});
    Order = Span*Sps;
    if mod(Order,2) ~= 0
        error('Sig.RRCSpan * Sig.Sps must be even.');
    end

    % Время в символьных интервалах. В особых точках берём пределы.
    t = (-Order/2:Order/2).'/Sps;
    AtZero = t == 0;
    AtEdge = abs(abs(4*Beta*t) - 1) < 10*eps;
    u = t(~AtZero & ~AtEdge);
    h = zeros(size(t));
    h(~AtZero & ~AtEdge) = (sin(pi*u*(1-Beta)) + ...
        4*Beta*u.*cos(pi*u*(1+Beta))) ./ (pi*u.*(1-(4*Beta*u).^2));
    h(AtZero) = 1 - Beta + 4*Beta/pi;
    if any(AtEdge)
        h(AtEdge) = Beta/sqrt(2)*((1+2/pi)*sin(pi/(4*Beta)) + ...
            (1-2/pi)*cos(pi/(4*Beta)));
    end
    h = h / norm(h);
end

function Code = PLDescrambler(Length)
    % ETSI EN 302 307-1, п. 5.5.4. Индекс скремблирования n = 0.
    Shift = 131072;
    x = false(Length+Shift,1);
    y = false(Length+Shift,1);
    x(1) = true;
    y(1:18) = true;
    for k = 1:numel(x)-18
        x(k+18) = xor(x(k+7), x(k));
        y(k+18) = xor(xor(y(k+10), y(k+7)), xor(y(k+5), y(k)));
    end
    z = xor(x,y);
    R = 2*double(z(Shift+1:end)) + double(z(1:Length));
    Code = (-1i).^R;
end
