# Security policy

## Reporting a vulnerability

Write to **anbs.dev@gmail.com**, the address published on
[the app's security page](https://yidhan.vercel.app/security). Please do not open a public
issue, pull request or discussion for a security problem.

Include what you found, how to reproduce it, and what an attacker could do with it. Do not
send anyone's notes, passphrase or recovery key, your own included.

Please tell us before telling anyone else, and give us a reasonable time to fix it. We will
not threaten you for reporting in good faith.

## Scope

In scope: the `main` branch of this repository, the web app at https://yidhan.vercel.app, and
its database rules and server functions. The iPhone and Android apps are in scope too, though
neither is released yet.

Anything that lets the server, or anyone without the passphrase, the recovery key or a share
link, read a note is the most serious kind of problem here.

Already known and accepted: tag names and timestamps are readable by the server. What leaves a
device is listed in [docs/reference/outbound-data.md](docs/reference/outbound-data.md).
