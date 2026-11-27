# ZipPush

Sign in to GitHub, pick or create a repo, drop in a zip — ZipPush pushes its contents as one commit.

- Sign in with GitHub's device code login (needs an OAuth App client ID) or a personal access token
- Create repos or pick from yours
- Strips `__MACOSX`, `.DS_Store`, `._*` and `.git`, and can use the contents of a single top-level folder
- Asks whether to **replace** the repo or **add & overwrite** when it already has files
- Keeps executable bits and symlinks; works on empty repos and new branches
- Open a zip from Files or the share sheet with "Open in ZipPush"
- Browse the code on any branch, view files and images, edit text files and commit, add or delete files
- Releases: download assets or the source zip, copy download links (swipe or long-press)
- Download the whole repo as a .zip

Every push to `main` builds `ZipPush.ipa` and publishes it to Releases.
