# Natsume rules for this fork

This fork is public. Every push can be read by anyone, and you cannot take it back.
Read [github.md](github.md) and [public-repo-rules.md](public-repo-rules.md) before you push or open a PR.

## Hard rules

- Before you run `gh` or `gh-as`, add `--repo xgao0068-hamster/airi`. If you forget it, the command can go to a different repository.
- Open each PR with `--base dev`. Never push to the upstream repository `moeru-ai/airi`. Never open a PR there.
- Before you commit, make sure `git config user.email` is a GitHub noreply address.
- Do not put private data in the repository. See [public-repo-rules.md](public-repo-rules.md).
- Put each file and directory name in English. Put Natsume code in English too. Strings that users see can use any language.
- Do not edit upstream files if the task does not need it. The task card lists the allowed exceptions.

## Checks

Run these two scripts from the repository root before you open a PR:

```sh
scripts/natsume/check-names.sh --base origin/dev
scripts/natsume/scan-secrets.sh --base origin/dev
```

The CI workflow `.github/workflows/natsume-ci.yml` runs the same checks and the Natsume tests.
It starts only by hand (`workflow_dispatch`). It does not run on a PR or on a push.
