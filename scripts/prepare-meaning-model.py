#!/usr/bin/env python3
"""Build Piko's on-device sentence model from BAAI's bge-small-en-v1.5 weights (MIT).

Writes two resources the app bundles, so finding a memory by meaning never needs the network:
  Meaning.mlmodelc   256 token ids and their mask -> 384 floats, unit length
  MeaningWords.txt   the word pieces, one per line, read by WordPieces.swift

Usage: prepare-meaning-model.py <weights dir> <output dir>
The weights dir holds config.json, vocab.txt and model.safetensors from
https://huggingface.co/BAAI/bge-small-en-v1.5 at the revision below.
Needs Python 3.12 with torch 2.7, transformers 5, coremltools 9 and numpy 2.2 (2.5 breaks coremltools).
"""
import hashlib
import pathlib
import shutil
import subprocess
import sys

REVISION = "5c38ec7c405ec4b44b94cc5a9bb96e735b38267a"
SHA256 = {
    "model.safetensors": "3c9f31665447c8911517620762200d2245a2518d6e7208acc78cd9db317e21ad",
    "vocab.txt": "07eced375cec144d27c900241f3e339478dec958f92fddbc551f295c992038a3",
}
TOKEN_COUNT = 256


def verify(weights: pathlib.Path) -> None:
    for name, expected in SHA256.items():
        digest = hashlib.sha256((weights / name).read_bytes()).hexdigest()
        if digest != expected:
            sys.exit(f"{name}: sha256 {digest} is not the pinned {expected}")


def convert(weights: pathlib.Path, output: pathlib.Path) -> None:
    import coremltools as ct
    import coremltools.optimize.coreml as cto
    import numpy as np
    import torch
    from transformers import BertModel

    bert = BertModel.from_pretrained(weights, attn_implementation="eager", add_pooling_layer=False).eval()

    class Meaning(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.embeddings, self.layers = bert.embeddings, bert.encoder.layer

        def forward(self, tokens, mask):
            hidden = self.embeddings(input_ids=tokens)
            # Padding must not be read. -1e4 still fits in 16-bit floats.
            attention = (1.0 - mask[:, None, None, :].to(hidden.dtype)) * -1e4
            for layer in self.layers:
                hidden = layer(hidden, attention)
                hidden = hidden[0] if isinstance(hidden, tuple) else hidden
            return torch.nn.functional.normalize(hidden[:, 0], dim=-1)

    tokens = torch.zeros(1, TOKEN_COUNT, dtype=torch.int32)
    mask = torch.ones(1, TOKEN_COUNT, dtype=torch.int32)
    with torch.no_grad():
        traced = torch.jit.trace(Meaning(), (tokens, mask), check_trace=False)
    package = ct.convert(
        traced,
        inputs=[ct.TensorType(name=name, shape=tokens.shape, dtype=np.int32) for name in ("tokens", "mask")],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT16)
    eight_bit = cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048)
    package = cto.linear_quantize_weights(package, cto.OptimizationConfig(
        op_type_configs={"linear": eight_bit, "gather": eight_bit}))
    package.short_description = "bge-small-en-v1.5, BAAI, MIT. 8-bit weights."
    path = output / "Meaning.mlpackage"
    shutil.rmtree(path, ignore_errors=True)
    package.save(str(path))
    shutil.rmtree(output / "Meaning.mlmodelc", ignore_errors=True)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(path), str(output)],
                   check=True, stdout=subprocess.DEVNULL)
    shutil.rmtree(path)


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    weights, output = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    verify(weights)
    output.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(weights / "vocab.txt", output / "MeaningWords.txt")
    convert(weights, output)
    print(f"Wrote the meaning model ({REVISION[:12]}) to {output}")


if __name__ == "__main__":
    main()
