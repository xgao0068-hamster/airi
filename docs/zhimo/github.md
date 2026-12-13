# GitHub commands for this fork

Every `gh` and `gh-as` command needs `--repo xgao0068-hamster/airi`. Every PR needs `--base dev`.

If you forget `--repo`, `gh` can use the upstream repository `moeru-ai/airi` as the default.
The fork has no PRs or issues in the upstream list. Keep it that way.

## Open a PR

Push the branch with `git push origin <branch>`. Run the push as its own command.
Then open the PR:

```sh
gh-as dev pr create --repo xgao0068-hamster/airi --base dev --head <branch> \
  --title "PRO-123 short summary" --body-file <body-file>
```

`gh-as` looks for its token settings by repository name. If it cannot find them in the fork checkout,
run it from a checkout that has them. Keep `--repo xgao0068-hamster/airi` in the command.

## Comment and read

```sh
gh-as dev pr comment <number> --repo xgao0068-hamster/airi --body-file <file>
gh pr view <number> --repo xgao0068-hamster/airi
gh pr checks <number> --repo xgao0068-hamster/airi
```

`gh repo view` does not take `--repo`. Write the repository as an argument:
`gh repo view xgao0068-hamster/airi`.

## Workflows

All upstream workflows are disabled in this fork. Do not enable them.
The only workflow that is ours is `natsume-ci.yml`. It starts by hand before a release.
