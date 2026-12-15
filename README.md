# BUILD YOURSELF — GitHub Pages

## Publish the website

1. Create or open your GitHub repository.
2. Upload **all files in this folder**, keeping `index.html` and `BUILD_YOURSELF_COSMIC_BG.webp` together in the repository root.
3. In the repository, open **Settings → Pages**.
4. Under **Build and deployment**, choose **Deploy from a branch**.
5. Select your publishing branch (usually `main`) and folder `/(root)`, then save.
6. Wait for GitHub Pages to publish and open the URL shown in Settings → Pages.

`index.html` is the website entry point. The `.webp` wallpaper is required by the page and must remain beside it with the exact filename shown.

## Optional files

- `setup.sql` is only needed if you are setting up the optional Supabase/database features. Do not run it on GitHub; run it in your own Supabase SQL Editor only if you intend to configure that backend.
- `source/BUILD_YOURSELF_ACTIVITY_AND_DEFAULTS.ps1` is the local PowerShell generator/source file. GitHub Pages does not run PowerShell; it serves the finished `index.html` and its assets.

## Important

If you already have a repository, upload these files to the repository root and allow GitHub to replace the existing `index.html` and wallpaper asset when prompted. Keep a backup or commit the old version first. Do not rename the wallpaper file unless you also update its references in `index.html`.
