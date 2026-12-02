% Проверка ClassSig.StepRx на тестовом кадре средствами base MATLAB.
rng(8);
Params = struct;
Params.Sig.isTransparent = false;
Params.Sig.SyncEnabled = true;
Params = SetParams(Params, 1, 'Russian');
Sig = ClassSig(Params, 'Russian');

% Тестовый кадр: SOF, место под PLS, случайные символы 32APSK и пилоты.
% Биты PLS и кодирование BCH/LDPC для проверки синхронизации не нужны.
Pilot = (1 + 1i)/sqrt(2);
SofBits = '01100011010010111010000010'.' - '0';
SOF = (1 - 2*SofBits) .* (1i).^mod((0:25).',2) * Pilot;
Points = [exp(1i*pi*(1:2:7).'/4); ...
    2.64*exp(1i*pi*(1:2:23).'/12); 4.64*exp(1i*pi*(1:2:31).'/16)];
Points = Points / sqrt(mean(abs(Points).^2));
TxData = Points(randi(32, 12960, 1));
PilotStarts = 1531 + (0:7)*1476;
Pilots = (0:35).' + PilotStarts;
Data = setdiff((91:13338).', Pilots(:));

Frame = zeros(13338,1);
Frame(1:26) = SOF;
Frame(Pilots(:)) = Pilot;
Frame(Data) = TxData;
Frame = Frame .* conj(Sig.Descrambler);

% Вставляем между символами нули и пропускаем сигнал через RRC.
sps = Sig.Sps;
Samples = zeros((numel(Frame)-1)*sps+1,1);
Samples(1:sps:end) = Frame;
TxSamples = conv(Samples, Sig.RRC);

% Расстройки подаются на вход приёмника только для проверки.
CFO = [0; -0.02; -0.01; 0.01; 0.02];
STO = [0; 3; 7; 11; 15];
CFOCoarse = zeros(size(CFO));
CFOEstimate = zeros(size(CFO));
STOEstimate = zeros(size(STO));
NoiseVariance = zeros(size(CFO));
for k = 1:numel(CFO)
    Rx = [zeros(STO(k),1); TxSamples];
    n = (0:numel(Rx)-1).';
    Rx = Rx .* exp(1i*(0.6 + 2*pi*CFO(k)*n/Params.Sig.Sps));
    if k > 1
        Rx = Rx + sqrt(1e-4/2)*(randn(size(Rx)) + 1i*randn(size(Rx)));
    end
    [Symbols, Info] = Sig.StepRx(Rx);
    assert(numel(Symbols) == numel(TxData));
    if k == 1
        % Модули проверяют порядок данных независимо от остаточной фазы.
        assert(norm(abs(Symbols) - abs(TxData))/norm(TxData) < 0.10, ...
            'Payload check failed.');
    end
    STOEstimate(k) = Info.STO;
    CFOCoarse(k) = Info.CFOCoarse;
    CFOEstimate(k) = Info.CFO;
    NoiseVariance(k) = Info.Variance;
end

disp(table(STO, STOEstimate, CFO, CFOCoarse, CFOEstimate, NoiseVariance))
assert(isequal(STOEstimate, STO), 'STO check failed.');
assert(all(abs(CFOEstimate - CFO) < 1e-4), 'CFO check failed.');
assert(all(isfinite(NoiseVariance) & NoiseVariance >= 0), ...
    'Pilot variance check failed.');
