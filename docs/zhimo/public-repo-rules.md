# Public repository rules

This fork is public. Treat every file, commit message, branch name, PR text, and comment as published.

## Do not put these in the fork

- Data about a real person, device, or network. For example names, email addresses, user names, host names, domains, IP addresses, and local paths.
- Tokens, passwords, API keys, and private keys.
- Recorded content, for example voice, chat logs, and screenshots of a private screen.
- Private keyword lists. They stay outside the fork. Only a local scan reads them.

In examples and tests, use reserved values: `example.com`, `user@example.com`, `192.0.2.0/24`, `198.51.100.0/24`, and `/home/user`.

## Names

- Put each new file name and directory name in English letters, digits, `-`, `_`, and `.`.
- Put Lua, TypeScript, and Rust code in English. After comments and strings are removed, no non-ASCII character can remain.
- Translation files in `packages/i18n` and text in `docs/` are not checked.

`scripts/natsume/check-names.sh` checks these rules.

## Secrets

`scripts/natsume/scan-secrets.sh` looks for common key and token shapes. It prints the file, the line, and the rule name. It never prints the matched text.
A clean scan does not prove that a file has no private data. Read your diff before you push.

## Commits

- The commit author email must be a GitHub noreply address.
- Do not rewrite pushed history. If private data is already pushed, stop and tell the project owner.

## Upstream

- Do not push to `moeru-ai/airi`. Do not open a PR or an issue there.
- Do not edit upstream files for Natsume work, except the files named in the task.
