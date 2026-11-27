# ZipPush

Sign in to GitHub, pick or create a repo, drop in a zip — ZipPush pushes its contents as one commit.

- Sign in with GitHub's device code login (needs an OAuth App client ID) or a personal access token
- Create repos or pick from yours
- Strips `__MACOSX`, `.DS_Store`, `._*` and `.git`, and can use the contents of a single top-level folder
- Asks whether to **replace** the repo or **add & overwrite** when it already has files
- Keeps executable bits and symlinks; works on empty repos and new branches
- Open a zip from Files or the share sheet with "Open in ZipPush"

Every push to `main` builds `ZipPush.ipa` and publishes it to Releases.
