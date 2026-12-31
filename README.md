# GitXplore

Browse, edit and push to your GitHub repos from your iPhone. Sign in, pick or create a repo, browse and edit code, grab release downloads, or drop in a zip and push it as one commit.

- Sign in with GitHub's device code login (needs an OAuth App client ID) or a personal access token
- Create repos or pick from yours, and delete them (swipe left, then confirm twice; needs the `delete_repo` scope)
- Rename a repo: swipe right or long-press it in the list, or use Rename repo on its page
- Shows each repo's full GitHub address; tap it to copy it
- Strips `__MACOSX`, `.DS_Store`, `._*` and `.git`, and can use the contents of a single top-level folder
- Asks whether to **replace** the repo or **add & overwrite** when it already has files
- Keeps executable bits and symlinks; works on empty repos and new branches
- Open a zip from Files or the share sheet with "Open in GitXplore"
- Browse the code on any branch, view files and images, edit text files and commit, add or delete files
- Releases: download assets or the source zip, copy download links (swipe or long-press)
- Download the whole repo as a .zip
- Actions: see workflow runs live, job logs (with an errors-only filter), re-run, cancel, and start workflows that have `workflow_dispatch`
- Build artifacts: download them (a single file inside, like an .ipa, opens straight in the share sheet), delete them, or publish them to a release
- Publish releases: pick files from an artifact or from Files, set the tag, title, notes, pre-release and latest; an existing tag gets the files added
- File picker works when GitXplore is signed with a normal certificate (the LiveContainer "Fix File Picker" fix is built in, so you don't need to turn it on)

Every push to `main` builds `GitXplore.ipa` and publishes it to Releases.
