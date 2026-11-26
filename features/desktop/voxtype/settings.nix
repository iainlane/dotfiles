# Voxtype settings shared by the darwin and Linux modules. Each of those adds
# the parts that only apply to its platform.
{pkgs}: let
  model = pkgs.parakeet-tdt-gguf;
in {
  engine = "parakeet";

  hotkey.mode = "push_to_talk";

  parakeet = {
    model = "${model}/${model.modelFile}";
    streaming = false;
  };

  output.notification.on_transcription = false;

  text.spoken_punctuation = true;
}
