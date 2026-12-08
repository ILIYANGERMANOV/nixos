# Browser QA: /qa's `qa-node` (Playwright, Chromium, viem and the qa-wallet
# helper) and `qa-mp4` (ffmpeg) on PATH, about 2.3 GiB of closure. A flavor
# that never runs /qa, such as the OpenCode review flavor, leaves it out. The
# `qa` skill stays in base: the prose every flavor loads names its path.
{ qa, ... }:
{
  runtime = [ qa ];
  # /qa's wallet key, handed out as the decrypted file's PATH for qa-wallet to
  # read, never as a value. A host without the secret gets no variable.
  secretFiles.QA_EVM_KEY_FILE = "qa-sepolia-key";
}
