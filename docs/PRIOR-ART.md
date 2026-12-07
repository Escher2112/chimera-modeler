# Prior art: fitting blob statues to scans (searched 2026-12-06)

What Chimera does (BlobFit.swift, BlobCarve.swift): a scanned object as tens of thousands of explicit, editable ellipsoids
(9 numbers each), blended by an exact log-sum-exp smooth minimum ("goop"), in a CSG tree with ADDING groups and
SUBTRACTING (carving) groups, fitted to the scan's signed distance field by Levenberg-Marquardt one blob at a time in
coarse-to-fine rounds, seeded as flat pads along the surface; then baked into a sparse brick distance field for drawing.
Measured: mean surface error 0.03-0.05 mm on 0.8-1.7 m objects (about 0.003% of size), both ways.

A literature search (web search plus the papers' own pages; every citation below was checked against arXiv, Crossref or
the publisher unless marked) found the building blocks established and the combination not found. "Not found" is the
search's result, not a claim of novelty: the search was thin in places.

## Established
- Blobby models: Blinn, "A generalization of algebraic surface drawing," SIGGRAPH 1982. https://doi.org/10.1145/965145.801290
- Fitting blobs to real range data by energy minimisation: Muraki, "Volumetric shape description of range data using
  'Blobby Model'," SIGGRAPH 1991. https://doi.org/10.1145/127719.122743 (additive primitives; face range data).
- Skeleton implicits fitted to scattered points: Bittar, Tsingos, Gascuel, Eurographics 1995. https://diglib.eg.org/handle/10.2312/6992
- Implicit fitting to scans without editable primitives: Carr et al., SIGGRAPH 2001 (RBF) https://doi.org/10.1145/383259.383266 ;
  Ohtake et al., MPU, SIGGRAPH 2003 https://doi.org/10.1145/1201775.882293 ; screened Poisson, Kazhdan and Hoppe 2013
  https://doi.org/10.1145/2487228.2487237
- Summed anisotropic Gaussians as a structured implicit: Genova et al., SIF, ICCV 2019 https://arxiv.org/abs/1904.06447
  (about 100 axis-aligned Gaussians, summed, no subtraction); LDIF, CVPR 2020 https://arxiv.org/abs/1912.06126
- Learned CSG with difference: UCSG-Net, NeurIPS 2020 https://arxiv.org/abs/2006.09102 ; CSG-Stump, ICCV 2021
  https://arxiv.org/abs/2108.11305 ; CAPRI-Net, CVPR 2022 https://arxiv.org/abs/2104.05652 ; CSGNet, CVPR 2018
  https://arxiv.org/abs/1712.08290 ; differentiable fuzzy booleans, SIGGRAPH 2024 https://arxiv.org/abs/2407.10954
- Primitive decompositions: superquadrics (CVPR 2019) https://arxiv.org/abs/1904.09970 ; Neural Parts (CVPR 2021)
  https://arxiv.org/abs/2103.10429 ; CvxNet (CVPR 2020) https://arxiv.org/abs/1909.05736
- Oriented Gaussians from images: 3D Gaussian Splatting 2023 https://arxiv.org/abs/2308.04079 ; SuGaR
  https://arxiv.org/abs/2311.12775 ; 2D Gaussian Splatting 2024 https://arxiv.org/abs/2403.17888 ; Gaussian surfels
  https://arxiv.org/abs/2404.17774 ; Gaussian Opacity Fields https://arxiv.org/abs/2404.10772 (all additive, image-fitted)
- Smooth union and subtraction by log-sum-exp on analytic SDF primitives (for contact generation, not scan fitting):
  arXiv 2602.20304 (abstract only read; title and authors not retrieved)
- Ellipsoid sets fitted to SDF grids: arXiv 2505.02350 (sparse ellipsoidal RBF networks); arXiv 2503.20066 (128-256
  ellipsoids, hard min); no subtractive groups seen.

## Not found in the search
- Tens of thousands of fitted, rotated ellipsoids combined by an exact log-sum-exp smooth minimum
- An adding-group / subtracting-group tree fitted per primitive by Levenberg-Marquardt to a real scan's distance field
- Accuracy near 0.003% of object size on real scans
- Surface-normal-aligned flat pads as seeds for such a fit

## Closest works
1. Muraki 1991 (blobs fitted to real range data). 2. Genova et al. 2019, SIF (many anisotropic Gaussians as one
implicit). 3. UCSG-Net / CAPRI-Net (SDF primitives in CSG with difference).
