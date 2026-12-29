#!/usr/bin/env python3
"""Lay out Piko's on-device voice, Bella, from the Kokoro-82M Core ML files (Apache 2.0).

Writes the resources the app bundles, read by Sources/PikoVoice, so speaking never needs the network:
  *.mlmodelc            the six steps from sounds to audio, and the two that sound out unknown words
  bella.bin             the voice, 510 rows of 256 floats
  sounds.json           every sound and its number
  letters.json          the same for spelling out unknown words
  words.txt names.txt   how 188k English words sound, sorted; names.txt minds capitals

Usage: prepare-voice-model.py <downloaded dir> <output dir>
The downloaded dir holds the files of https://huggingface.co/FluidInference/kokoro-82m-coreml
at the revision below, under the same names. Needs only Python 3.
"""
import array
import hashlib
import json
import pathlib
import shutil
import sys

REVISION = "2a6fab11d9a58509115c37b56a82a1b3357893b9"
# One digest over the name and content of every file read below.
SHA256 = "f9669d518b8b1d91f1c542209b7d28a3b8cd8af9989c5c267923e0b2e4204e0f"
MODELS = {
    "ANE/KokoroAlbert": "Albert",
    "ANE/KokoroPostAlbert": "Durations",
    "ANE/KokoroProsody_v2": "Prosody",
    "ANE/KokoroNoise_v2": "Noise",
    "ANE/KokoroVocoder": "Vocoder",
    "ANE/KokoroTail_v2": "Tail",
    "G2PEncoder": "LettersIn",
    "G2PDecoder": "SoundsOut",
}
FILES = ["ANE/vocab.json", "g2p_vocab.json", "us_lexicon_cache.json", "voices/af_bella.json"]


def verify(source: pathlib.Path) -> None:
    paths = [source / name for name in FILES]
    for name in MODELS:
        paths += [path for path in (source / f"{name}.mlmodelc").rglob("*") if path.is_file()]
    digest = hashlib.sha256()
    for path in sorted(paths):
        digest.update(f"{path.relative_to(source)}\0{hashlib.sha256(path.read_bytes()).hexdigest()}\n".encode())
    if digest.hexdigest() != SHA256:
        sys.exit(f"sha256 {digest.hexdigest()} is not the pinned {SHA256}")


def write_words(words: dict, output: pathlib.Path) -> None:
    # Sorted by bytes: WordSounds.swift finds a word by halving, straight from the file.
    lines = sorted(f"{word}\t{''.join(sounds)}\n".encode() for word, sounds in words.items())
    output.write_bytes(b"".join(lines))


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    source, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    verify(source)
    output.mkdir(parents=True, exist_ok=True)
    for name, target in MODELS.items():
        shutil.copytree(source / f"{name}.mlmodelc", output / f"{target}.mlmodelc", dirs_exist_ok=True)
    shutil.copyfile(source / "ANE/vocab.json", output / "sounds.json")
    shutil.copyfile(source / "g2p_vocab.json", output / "letters.json")
    lexicon = json.loads((source / "us_lexicon_cache.json").read_text())
    write_words(lexicon["lower"], output / "words.txt")
    write_words(lexicon["caseSensitive"], output / "names.txt")
    voice = json.loads((source / "voices/af_bella.json").read_text())
    rows = array.array("f", [value for row in range(1, 511) for value in voice[str(row)]])
    if len(rows) != 510 * 256:
        sys.exit("The voice file does not hold 510 rows of 256 numbers")
    (output / "bella.bin").write_bytes(rows.tobytes())
    print(f"Wrote Bella ({REVISION[:12]}) to {output}")


if __name__ == "__main__":
    main()
