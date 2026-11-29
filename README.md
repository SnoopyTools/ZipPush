# GitXplore

Browse, edit and push to your GitHub repos from your iPhone. Sign in, pick or create a repo, browse and edit code, grab release downloads, or drop in a zip and push it as one commit.

- Sign in with GitHub's device code login (needs an OAuth App client ID) or a personal access token
- Create repos or pick from yours, and delete them (swipe left, then confirm twice; needs the `delete_repo` scope)
- Shows each repo's full GitHub address; tap it to copy it
- Strips `__MACOSX`, `.DS_Store`, `._*` and `.git`, and can use the contents of a single top-level folder
- Asks whether to **replace** the repo or **add & overwrite** when it already has files
- Keeps executable bits and symlinks; works on empty repos and new branches
- Open a zip from Files or the share sheet with "Open in GitXplore"
- Browse the code on any branch, view files and images, edit text files and commit, add or delete files
- Releases: download assets or the source zip, copy download links (swipe or long-press)
- Download the whole repo as a .zip

Every push to `main` builds `GitXplore.ipa` and publishes it to Releases.
