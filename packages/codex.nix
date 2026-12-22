{ lib, stdenvNoCC, fetchurl, zstd }:

stdenvNoCC.mkDerivation rec {
  pname = "codex";
  version = "0.179.0";

  src = fetchurl {
    url = "https://github.com/openai/codex/releases/download/rust-v${version}/codex-package-x86_64-unknown-linux-musl.tar.zst";
    hash = "sha256-2vAqw0F3XH8IBI03Dqf2XXyfrqxPa4iCelz1vVen4ck=";
  };

  nativeBuildInputs = [ zstd ];
  dontUnpack = true;
  # The daemon verifies and copies the release tree, including its binaries.
  dontFixup = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/libexec/codex" "$out/bin"
    tar --zstd -xf "$src" -C "$out/libexec/codex"
    ln -s ../libexec/codex/bin/codex "$out/bin/codex"
    ln -s ../libexec/codex/bin/codex-code-mode-host "$out/bin/codex-code-mode-host"
    runHook postInstall
  '';

  meta = {
    description = "OpenAI Codex CLI";
    homepage = "https://github.com/openai/codex";
    license = lib.licenses.asl20;
    mainProgram = "codex";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
