Server.default = Server.internal;
s.options.numInputBusChannels = 0;

if (thisProcess.platform.name == \osx) {
    s.options.inputStreamsEnabled = String.fill(32, $0);
};

SuperDirt.start(server: s);
s.doWhenBooted({}, onFailure: { 1.exit; });
