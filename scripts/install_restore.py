# /// script
# requires-python = ">=3.11,<3.12"
# dependencies = ["torch==2.8.0", "coremltools==9.0", "numpy==1.26.4"]
# ///
"""uv run scripts/install_restore.py — convert official SRVGGNetCompact weights locally."""
from pathlib import Path
import hashlib
import tempfile
import urllib.request
import torch
from torch import nn
import coremltools as ct

root = Path.home() / "Library/Application Support/DeArtifactStudio"
root.mkdir(parents=True, exist_ok=True)
target = root / "RestoreV1.mlpackage"
url = "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth"
digest = "8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292"


class Restore(nn.Module):
    def __init__(self):
        super().__init__()
        layers = []
        for i in range(33):
            layers.extend([nn.Conv2d(64 if i else 3, 64, 3, padding=1), nn.PReLU(64)])
        self.body = nn.Sequential(*layers, nn.Conv2d(64, 3, 3, padding=1))

    def forward(self, x):
        return torch.clamp(x + self.body(x), 0, 1) * 255


if target.exists():
    print(target)
    raise SystemExit
with tempfile.TemporaryDirectory(dir=root) as tmp:
    path = Path(tmp) / "model.pth"
    urllib.request.urlretrieve(url, path)
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError("Unexpected checkpoint checksum")
    state = torch.load(path, map_location="cpu", weights_only=True)["params"]
    # PixelShuffle(4) followed by 4x4 box averaging is linear. Fold it into
    # the output convolution before clipping to keep the native resolution.
    for key in ["body.66.weight", "body.66.bias"]:
        t = state[key]
        state[key] = t.reshape(3, 16, *t.shape[1:]).mean(1)
    net = Restore().eval()
    net.load_state_dict(state)
    traced = torch.jit.trace(net, torch.zeros(1,3,256,256), check_trace=False)
    m = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=(1,3,256,256), scale=1/255)],
                   outputs=[ct.ImageType(name="clean")], minimum_deployment_target=ct.target.macOS14)
    m.short_description = "Native-size restoration adapted from " + url
    package = Path(tmp) / target.name
    m.save(str(package))
    package.rename(target)
    print(target)
