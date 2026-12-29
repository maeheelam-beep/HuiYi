#!/usr/bin/env python3
"""Fetch and verify Huiyi's pinned iOS speech dependencies. Python 3.9+, no packages."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ASR = ROOT / "ASR"
SHERPA = "sherpa-onnx-v2.0.4-ios-static.xcframework.zip"
ORT = "onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip"
XASR = "sherpa-onnx-x-asr-960ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05"
DIARIZER = "Models/MeetingDIH2.mlmodelc/"
REVISION = "28ce1b1f8ef186729df63b3886fbaae7bc10c4a1"
LS_EEND = (f"https://huggingface.co/FluidInference/ls-eend-coreml/resolve/{REVISION}/"
           "optimized/dih2/100ms/ls_eend_dih2_100ms.mlmodelc/")

# Archive hashes plus an allowlist of installed files, including both simulator slices.
ARCHIVES = {
    SHERPA: ("https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/",
             "4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979"),
    ORT: ("https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/",
          "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"),
    XASR + ".tar.bz2": ("https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/",
                        "0a92b798bd6801c333c7ce8aebf5ba769bfe7f3f3511699a67837b2288428603"),
}
FILES = {
  "Frameworks/onnxruntime.xcframework/Info.plist": "6e349933650bedc907bacf5a5cced6a0a586b19c059b0a69af5b79341003a3f6",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/coreml_provider_factory.h": "d6430c47d2b076d4a40ba6523e78d75cc4c4b0e5604fb280168891331b057ade",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/cpu_provider_factory.h": "0de52d129c718c07ee71a16b4953d8d483df019746a11caad77a0650a2f4ed47",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_c_api.h": "b69a133143c0da61782b2b02cc8a620d21ac139231fd211719776d10385135c1",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_cxx_api.h": "c6bf005e4063b7db911d0a6b030452bcb9d4fc5e87530a39d94c4a5fcd311b61",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_cxx_inline.h": "97f960b1bc4a372918893ef4c77102dee725ccfce0d76607f4570b03e7e28325",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_env_config_keys.h": "2d531fef7dd4ffd22f35d219e1a795dbaa1c94a4a7fd29397c0982232e4ca332",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_ep_c_api.h": "db86df0f846b8d3bdbf429a5c76c5805293196575ca3c475878612591cd18e51",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_ep_device_ep_metadata_keys.h": "855ce482f28f6e10d6c364b7e7c39bc79ded58d2d12a6fe04d0a63fee5249a20",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_error_code.h": "5ce3b054e798eced8d14f5b86e98692fd33470463f96194ce0700a2d53dd8721",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_experimental_c_api.h": "8eba5f79972508e19ed9c2c0f5b78491ac4a34bf00c023f6b2adf5505bab3bfa",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_experimental_cxx_api.h": "f7a36d1547d85def0761c94fccb0f7d1afce7ad719c81df4c89a954f890ef3d4",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_float16.h": "88b242845d25981633a0bbd1c148e273cf8bfb016ea3f57c4af41a06530f72b0",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_lite_custom_op.h": "5ac84897a95ee5fa5b5bbbeb84dd51f0768e83b293716b147f114e63b28fdf85",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_run_options_config_keys.h": "973037c14b0f1af0854ae25cd676776f79dbcfd2a6791f6ee17a5374c2a62550",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Headers/onnxruntime_session_options_config_keys.h": "f3a80fcec7fa9e38de3191fc48714231892bc9c5dc8a06adecebf946a1937a29",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Info.plist": "a52c30ae10fe0c45b13893db52800714eca412f5c12ccb6039ee7aff881080d5",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/Modules/module.modulemap": "4e9e611a0bd7f4e05e27ab8f3242d183416184d2d4be5f4f3fbd9aa3692c8901",
  "Frameworks/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/onnxruntime": "45f514c9eeb397c1047af5e00050c8e84ecd37c75c7db12854bdef48e86b2be4",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/coreml_provider_factory.h": "d6430c47d2b076d4a40ba6523e78d75cc4c4b0e5604fb280168891331b057ade",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/cpu_provider_factory.h": "0de52d129c718c07ee71a16b4953d8d483df019746a11caad77a0650a2f4ed47",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_c_api.h": "b69a133143c0da61782b2b02cc8a620d21ac139231fd211719776d10385135c1",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_cxx_api.h": "c6bf005e4063b7db911d0a6b030452bcb9d4fc5e87530a39d94c4a5fcd311b61",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_cxx_inline.h": "97f960b1bc4a372918893ef4c77102dee725ccfce0d76607f4570b03e7e28325",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_env_config_keys.h": "2d531fef7dd4ffd22f35d219e1a795dbaa1c94a4a7fd29397c0982232e4ca332",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_ep_c_api.h": "db86df0f846b8d3bdbf429a5c76c5805293196575ca3c475878612591cd18e51",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_ep_device_ep_metadata_keys.h": "855ce482f28f6e10d6c364b7e7c39bc79ded58d2d12a6fe04d0a63fee5249a20",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_error_code.h": "5ce3b054e798eced8d14f5b86e98692fd33470463f96194ce0700a2d53dd8721",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_experimental_c_api.h": "8eba5f79972508e19ed9c2c0f5b78491ac4a34bf00c023f6b2adf5505bab3bfa",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_experimental_cxx_api.h": "f7a36d1547d85def0761c94fccb0f7d1afce7ad719c81df4c89a954f890ef3d4",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_float16.h": "88b242845d25981633a0bbd1c148e273cf8bfb016ea3f57c4af41a06530f72b0",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_lite_custom_op.h": "5ac84897a95ee5fa5b5bbbeb84dd51f0768e83b293716b147f114e63b28fdf85",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_run_options_config_keys.h": "973037c14b0f1af0854ae25cd676776f79dbcfd2a6791f6ee17a5374c2a62550",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers/onnxruntime_session_options_config_keys.h": "f3a80fcec7fa9e38de3191fc48714231892bc9c5dc8a06adecebf946a1937a29",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Info.plist": "a52c30ae10fe0c45b13893db52800714eca412f5c12ccb6039ee7aff881080d5",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/Modules/module.modulemap": "4e9e611a0bd7f4e05e27ab8f3242d183416184d2d4be5f4f3fbd9aa3692c8901",
  "Frameworks/onnxruntime.xcframework/ios-arm64_x86_64-simulator/onnxruntime.framework/onnxruntime": "948c78175cf7b3449adc960cc4caa421bc40f33b98b4598f49194aa18fc3592a",
  "Frameworks/sherpa-onnx.xcframework/Info.plist": "20ea0fb986bf86e750384324c3ff8006bef296b4fe04896e6714ba9bab218b84",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64/SherpaOnnxC.framework/Headers/sherpa-onnx/c-api/c-api.h": "584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64/SherpaOnnxC.framework/Info.plist": "c297202850dc1992771b7fc5e91a67d86900560358ff99a2e6ff51d3738d06a2",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64/SherpaOnnxC.framework/Modules/module.modulemap": "b8a4f253774183fa531116df4772eca938f310908745e1be1e01d67eb1288ab2",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64/SherpaOnnxC.framework/SherpaOnnxC": "2037d5662ba97fb26c3c2ac92a648067ddc2711a85c14e0be6fabee3d3485431",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/Headers/sherpa-onnx/c-api/c-api.h": "584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/Info.plist": "c297202850dc1992771b7fc5e91a67d86900560358ff99a2e6ff51d3738d06a2",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/Modules/module.modulemap": "b8a4f253774183fa531116df4772eca938f310908745e1be1e01d67eb1288ab2",
  "Frameworks/sherpa-onnx.xcframework/ios-arm64_x86_64-simulator/SherpaOnnxC.framework/SherpaOnnxC": "a62d81559e27071167ed9e2e6c57aaea591c1edf821a35c71add13c621d2bb93",
  "Models/MeetingDIH2.mlmodelc/analytics/coremldata.bin": "bbc1211c80f5d2d6a66d9a9a8588f469eb038399ffa9625b2bd5e7675d88e026",
  "Models/MeetingDIH2.mlmodelc/coremldata.bin": "c08015c27fd3eb10b72b9dcf0cc5426bbc510677b6c471695746401352d58f94",
  "Models/MeetingDIH2.mlmodelc/metadata.json": "3cc3c02afe589858c66bf6ffd422c251cd145003c48ce23bc094d904855c2d8f",
  "Models/MeetingDIH2.mlmodelc/model.mil": "036a1b0a14ffc42e0ff66a16c955b1a79cbd95409d44c4cc571b29bbec79b86d",
  "Models/MeetingDIH2.mlmodelc/weights/weight.bin": "4387c7c31bad0c5b3ca91db8c92f0e25fa701bf2cf5ba182f8edc39a0a51825b",
  "Models/decoder.onnx": "a1cbc9eac2d5e3fb6617a218c67ad6daaa7f4e0fd225f08b2c22ab0413c8c257",
  "Models/encoder.int8.onnx": "017e3cf23097302dbc57ebd72cf4a209cf55c367920669e2d9ce9c0381a96ddd",
  "Models/joiner.int8.onnx": "aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3",
  "Models/tokens.txt": "b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c"
}


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def local_path(folder, name):
    """Destinations come from FILES only. Never follow symlinks in an asset tree."""
    if folder.is_symlink():
        raise ValueError(f"Use a real directory instead of a symlink: {folder}")
    path = folder
    for segment in name.split("/"):
        if segment in ("", ".", "..") or "\\" in segment:
            raise ValueError(f"Unsafe path: {name}")
        path = path / segment
        if path.is_symlink():
            raise ValueError(f"Refusing to follow a symlink: {path}")
    return path


def valid(path, digest):
    if not path.exists():
        return False
    if not path.is_file() or sha256(path) != digest:
        raise ValueError(f"Unexpected file or SHA-256 mismatch: {path}\n"
                         "Move the conflicting file aside before retrying.")
    return True


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not newurl.startswith("https://"):
            raise ValueError("Download did not redirect to HTTPS")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(cache, name, url, digest, offline):
    path = local_path(cache, name)
    if valid(path, digest):
        return path
    if offline:
        raise ValueError(f"Not in offline cache: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": "Huiyi-asset-setup/1"})
    opener = urllib.request.build_opener(HTTPSRedirect())
    print("Downloading", name, flush=True)
    for attempt in range(3):
        try:
            with tempfile.NamedTemporaryFile(dir=path.parent) as tmp:
                with opener.open(request, timeout=120) as stream:
                    shutil.copyfileobj(stream, tmp, 1024 * 1024)
                tmp.flush()
                if sha256(Path(tmp.name)) != digest:
                    raise ValueError(f"SHA-256 mismatch for download: {name}")
                os.link(tmp.name, path)
            return path
        except OSError:
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)


def unpack(archive, prefix, targets, staging):
    """Copy only named regular files. No extractall(), scripts, links or sample audio."""
    def copy(stream, name):
        target = local_path(staging, name)
        target.parent.mkdir(parents=True, exist_ok=True)
        with stream, target.open("xb") as output:
            shutil.copyfileobj(stream, output, 1024 * 1024)

    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as z:
            for name in targets:
                member = z.getinfo(name[len("Frameworks/"):])
                if member.is_dir() or (member.external_attr >> 16) & 0o170000 == 0o120000:
                    raise ValueError(f"Invalid framework entry: {name}")
                copy(z.open(member), name)
    else:
        wanted = {XASR + "/" + name[len(prefix):]: name for name in targets}
        with tarfile.open(archive, "r|bz2") as source:
            for entry in source:
                if entry.name not in wanted:
                    continue
                if not entry.isfile():
                    raise ValueError(f"Invalid speech model entry: {entry.name}")
                copy(source.extractfile(entry), wanted[entry.name])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-only", action="store_true", help="Check installed files without writing or downloading")
    parser.add_argument("--offline", action="store_true", help="Restore missing files from the local cache only")
    parser.add_argument("--cache", type=Path, default=ROOT / ".asset-cache", help="Download cache (default: .asset-cache)")
    args = parser.parse_args()
    if not ASR.is_dir() or not (ROOT / "Duologue.xcodeproj").is_dir():
        raise ValueError("Place this script in scripts/ inside the project.")
    missing = [name for name, digest in FILES.items() if not valid(local_path(ASR, name), digest)]
    if args.verify_only and missing:
        raise ValueError(f"{len(missing)} missing files. Run python3 scripts/setup-assets.py first.")
    if missing:
        cache = args.cache.expanduser()
        with tempfile.TemporaryDirectory(prefix=".setup-", dir=ASR) as tmp:
            staging = Path(tmp)
            for prefix, archive in [
                ("Frameworks/sherpa-onnx.xcframework/", SHERPA),
                ("Frameworks/onnxruntime.xcframework/", ORT),
                ("Models/", XASR + ".tar.bz2"),
            ]:
                targets = [n for n in missing if n.startswith(prefix) and not n.startswith(DIARIZER)]
                if targets:
                    base, digest = ARCHIVES[archive]
                    source = fetch(cache, archive, base + archive, digest, args.offline)
                    unpack(source, prefix, targets, staging)
            for name in missing:
                if name.startswith(DIARIZER):
                    source = fetch(cache, name, LS_EEND + name[len(DIARIZER):], FILES[name], args.offline)
                    destination = local_path(staging, name)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, destination)
            # Stage and verify every missing file before publishing any changes.
            for name in missing:
                if not valid(local_path(staging, name), FILES[name]):
                    raise ValueError(f"Archive lacks expected file: {name}")
            for name in missing:
                destination = local_path(ASR, name)
                destination.parent.mkdir(parents=True, exist_ok=True)
                os.link(local_path(staging, name), destination)
    print(f"Verified {len(FILES)} files in ASR/Frameworks and ASR/Models.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, tarfile.TarError, zipfile.BadZipFile) as exc:
        sys.exit(f"Asset setup failed: {exc}")
