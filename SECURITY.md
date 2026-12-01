# Security policy

## What is in scope

- **A way past the guard** in the template (`template/`): any query that `ClaudeMcpQueryTool` accepts and that returns data from a blocked object, or any request that `ClaudeMcpRecordTool` accepts and that writes to a blocked object or links a record to one.
- A wizard bug (`docs/index.html`) that generates a block list different from the one the admin selected.
- A guide step that, if followed, gives Claude more access than the guide says.

Out of scope: limits that the docs already state (see [guides/security.md](guides/security.md)). Example: free text on an allowed object that contains email content, or data that the user can already read through another channel.

## How to report

Please **do not** open a public issue for a guard bypass.

Use GitHub's private reporting: **Security** tab → **Report a vulnerability**. Include the exact SOQL or tool input, the block-list rows you used, and what came back. You should get an answer within 7 days.

## Supported versions

Only the latest release gets fixes. After you update the template, deploy it again and run [verify.md](template/scripts/verify.md).
