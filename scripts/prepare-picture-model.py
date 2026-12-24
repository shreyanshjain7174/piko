#!/usr/bin/env python3
"""Build Piko's on-device picture-and-text model from Google's SigLIP 2 weights (Apache 2.0).

Writes three resources the app bundles, so photo search never needs the network:
  PictureVision.mlmodelc   256x256 image  -> 768 floats, unit length
  PictureText.mlmodelc     64 token ids   -> 768 floats, unit length
  PictureTokens.bin        the tokenizer's characters and merges, read by PictureTokenizer.swift

Usage: prepare-picture-model.py <weights dir> <output dir>
The weights dir holds config.json, tokenizer.json and model.safetensors from
https://huggingface.co/google/siglip2-base-patch16-256 at the revision below.
Needs Python 3.12 with torch 2.7, transformers 5, coremltools 9 and numpy 2.2 (2.5 breaks coremltools).
"""
import hashlib
import json
import pathlib
import shutil
import struct
import subprocess
import sys

REVISION = "3f9f96cb90da5dbc758b01813f2f6f1aee24c1ab"
SHA256 = {
    "model.safetensors": "6125cacc01fa93bdc98a0c5101cefcd69b2ed1f8ab4f38d86f4ad5984f5dc863",
    "tokenizer.json": "cb9140fae3ac5122c972d37adf83e1248471a38147ad76f8215c8872c6fd8322",
}
IMAGE_SIDE = 256
TOKEN_COUNT = 64
MAGIC = b"PKTK0001"


def verify(weights: pathlib.Path) -> None:
    for name, expected in SHA256.items():
        digest = hashlib.sha256()
        with open(weights / name, "rb") as handle:
            while chunk := handle.read(1 << 22):
                digest.update(chunk)
        if digest.hexdigest() != expected:
            sys.exit(f"{name}: sha256 {digest.hexdigest()} is not the pinned {expected}")


def write_tokens(weights: pathlib.Path, output: pathlib.Path) -> None:
    """Characters sorted by scalar, byte fallbacks, then merges sorted by (left, right)."""
    model = json.loads((weights / "tokenizer.json").read_text(encoding="utf-8"))["model"]
    vocab = model["vocab"]
    characters = sorted((ord(token), index) for token, index in vocab.items() if len(token) == 1)
    # A few bytes, such as tab, have only a plain character token.
    fallbacks = [vocab.get(f"<0x{byte:02X}>", vocab.get(chr(byte), 3)) for byte in range(256)]
    merges = []
    for rank, merge in enumerate(model["merges"]):
        left, right = merge if isinstance(merge, list) else merge.split(" ")
        merges.append((vocab[left], vocab[right], rank, vocab[left + right]))
    merges.sort()
    with open(output / "PictureTokens.bin", "wb") as handle:
        handle.write(MAGIC)
        handle.write(struct.pack("<II", len(characters), len(merges)))
        for row in characters:
            handle.write(struct.pack("<II", *row))
        handle.write(struct.pack("<256I", *fallbacks))
        for row in merges:
            handle.write(struct.pack("<IIII", *row))


def convert(weights: pathlib.Path, output: pathlib.Path) -> None:
    import coremltools as ct
    import coremltools.optimize.coreml as cto
    import numpy as np
    import torch
    from transformers import SiglipModel

    model = SiglipModel.from_pretrained(weights, attn_implementation="eager").eval()

    class Vision(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.vision = model.vision_model

        def forward(self, image):
            return torch.nn.functional.normalize(self.vision(pixel_values=image).pooler_output, dim=-1)

    class Text(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.text = model.text_model

        def forward(self, tokens):
            return torch.nn.functional.normalize(self.text(input_ids=tokens).pooler_output, dim=-1)

    image = torch.zeros(1, 3, IMAGE_SIDE, IMAGE_SIDE)
    tokens = torch.zeros(1, TOKEN_COUNT, dtype=torch.int32)
    jobs = [
        ("PictureVision", Vision(), image, ct.ImageType(
            name="image", shape=image.shape, scale=1 / 127.5, bias=[-1, -1, -1],
            color_layout=ct.colorlayout.RGB)),
        ("PictureText", Text(), tokens, ct.TensorType(name="tokens", shape=tokens.shape, dtype=np.int32)),
    ]
    for name, module, example, spec in jobs:
        with torch.no_grad():
            traced = torch.jit.trace(module, example, check_trace=False)
        package = ct.convert(
            traced, inputs=[spec], outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
            minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT16)
        # Position embeddings stay at 16 bits: at 8 bits, picture vectors drift to 0.88 cosine
        # from the original. Leaving them alone keeps 0.999 at the same file size.
        eight_bit = cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048)
        package = cto.linear_quantize_weights(package, cto.OptimizationConfig(
            op_type_configs={"linear": eight_bit, "gather": eight_bit}))
        package.short_description = "SigLIP 2 base patch16-256, Google, Apache 2.0. 8-bit weights."
        path = output / f"{name}.mlpackage"
        shutil.rmtree(path, ignore_errors=True)
        package.save(str(path))
        shutil.rmtree(output / f"{name}.mlmodelc", ignore_errors=True)
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(path), str(output)],
                       check=True, stdout=subprocess.DEVNULL)
        shutil.rmtree(path)


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    weights, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    verify(weights)
    output.mkdir(parents=True, exist_ok=True)
    write_tokens(weights, output)
    convert(weights, output)
    print(f"Wrote the picture model ({REVISION[:12]}) to {output}")


if __name__ == "__main__":
    main()
