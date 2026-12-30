# /// script
# requires-python = ">=3.10"
# dependencies = ["numpy", "pillow", "scipy", "matplotlib"]
# ///
"""Compare pixel residuals at identical coordinates, without rendering a fitted motif."""
import argparse
from pathlib import Path
import numpy as np
from PIL import Image, ImageOps
from scipy.ndimage import gaussian_filter
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


def residual(path):
    with Image.open(path) as source:
        rgb = np.asarray(ImageOps.exif_transpose(source).convert("RGB"), dtype=float)
    y = np.sum(rgb * [.2126, .7152, .0722], axis=2)
    # Downweight edges independently of any generator or reference pattern.
    def detail(x):
        high = x - gaussian_filter(x, 3)
        return high / (1 + gaussian_filter(abs(high), 3))**2
    return np.stack([detail(x) for x in (y, rgb[:,:,0]-y, rgb[:,:,2]-y)])


def harmonic_rows(h, k):
    j = np.arange(1, min(21, (h//2-4)//k)+1)
    return k*np.r_[-j,j]


def spectrum(d, k):
    # Compare harmonics with nearby off-grid samples, at the same horizontal frequency.
    rows = harmonic_rows(d.shape[1], k)
    values = np.abs(d[:,rows[:,None]+np.arange(-3,4),k])
    return values[:,:,3]/np.maximum(values[:,:,[0,1,2,4,5,6]].mean(2), 1e-10)


def fold(d, k):
    # Bin measured pixels by position within a repeat. No synthetic tiling.
    h,w = d.shape[1:]
    n = min(64, min(w,h)//k)
    index = ((np.arange(h)*k%h)*n//h)[:,None]*n + (np.arange(w)*k%w)*n//w
    counts = np.bincount(index.ravel(), minlength=n*n)
    mean = [np.bincount(index.ravel(), weights=c.ravel(), minlength=n*n)/np.maximum(counts,1) for c in d]
    return np.sqrt(np.mean(np.square(mean),axis=0)).reshape(n,n)


def audit(a, b, k):
    if a.shape != b.shape:
        raise ValueError("Input and output sizes differ")
    transforms = [np.fft.fft2(x) / np.prod(x.shape[1:]) for x in (a,b)]
    scores = [spectrum(z,k) for z in transforms]
    # Freeze the original locations, including channel, for post-treatment measurement.
    ids = np.argsort(scores[0].ravel())[-5:]
    print("top five original ratios / same bins after",*[np.round(s.ravel()[ids],2) for s in scores])
    channels, indices = np.unravel_index(ids, scores[0].shape)
    rows = harmonic_rows(a.shape[1], k)[indices]
    coeff = [z[channels,rows,k] for z in transforms]
    print("relative amplitudes",np.round(abs(coeff[1])/np.maximum(abs(coeff[0]),1e-12),3))
    print("combined amplitude ratio",np.linalg.norm(coeff[1])/max(np.linalg.norm(coeff[0]),1e-12))
    # Inverse projection using the measured complex values including phase.
    # Use the original strongest channel only; keep its bins fixed for both panels.
    channel = channels[-1]
    selected = rows[channels == channel]
    bands = []
    for z in transforms:
        band = np.zeros_like(z[channel])
        band[selected,k] = z[channel,selected,k]
        h,w = band.shape
        bands.append(np.fft.ifft2(band).real[:3*h//k,:3*w//k]*2*h*w)
    return [fold(x,k) for x in (a,b)],bands


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('files',nargs='+',type=Path)
    p.add_argument('--count',type=int,required=True,help='Repeat count reported for the originals')
    p.add_argument('--output',type=Path,default=Path('audit.png'))
    args = p.parse_args()
    if len(args.files)%2 or not 6 <= args.count <= 32:
        p.error('Supply original/output pairs and a repeat count from 6 to 32')
    pairs = list(zip(args.files[::2],args.files[1::2]))
    fig,axes = plt.subplots(4,len(pairs),squeeze=False,figsize=(3.4*len(pairs),12),layout='constrained')
    for i,(src,dst) in enumerate(pairs):
        print(i+1,src.name)
        images,bands = audit(residual(src),residual(dst),args.count)
        cap = max(np.percentile(images[0],99.8),1e-10)
        for row,img in enumerate(images):
            ax = axes[row,i]
            ax.imshow(img,cmap='magma',vmin=0,vmax=cap,interpolation='nearest')
            ax.set_title(f"#{i+1}   {'Before' if not row else 'After'}")
            ax.axis('off')
        limit = max(abs(bands[0]).max(),1e-10)
        for row,band in enumerate(bands):
            ax = axes[row+2,i]
            ax.imshow(band,cmap='gray',vmin=-limit,vmax=limit,interpolation='nearest')
            ax.set_title(f"#{i+1}   Selected bins   {'before' if not row else 'after'}")
            ax.axis('off')
    fig.savefig(args.output,dpi=160)


if __name__ == '__main__':
    main()
