# The GTK4 frontend takes its source and vendored crates from this variant.
# Both packages must use the same revision because their socket protocol
# can change between releases.
_: final: _prev: {
  voxtype-onnx = final.voxtype.override {onnxSupport = true;};
}
