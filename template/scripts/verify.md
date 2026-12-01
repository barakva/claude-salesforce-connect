# Verify the custom connector (leak test)

Run this after every deploy, in the sandbox first and then in production. It takes about 15 minutes.
Do it **as a test user**, not as an admin. An admin with "View All Data" sees more, so the test proves less.

## Before you start

- [ ] A test user exists. Use a normal (non-admin) profile that can read Accounts and Opportunities.
- [ ] The test user has the **Claude MCP User** permission set. For the read-and-edit server, also **Claude MCP Editor**.
- [ ] The custom server is **active**, and `check-servers` shows no active standard server:
  ```bash
  ./scripts/check-servers.sh --org <alias>      # Windows: .\scripts\check-servers.ps1 -Org <alias>
  ```
- [ ] The test user connected the custom connector in Claude (Customize → Connectors → your connector → Connect) and signed in to Salesforce as the test user.
- [ ] In Claude, open a **new chat** and turn on only this connector. Turn off web search, so Claude cannot answer from other sources.

Tip: paste the exact SOQL from the table. Ask Claude: *"Run this exact SOQL with the Salesforce query tool and show me the tool's raw response: …"*. That tests the guard, not Claude's wording.

## Tests

Write the result (pass / fail) in the last column. Every row must pass.

| # | What you ask Claude | Expected result | Result |
|---|---|---|---|
| 1 | "List 5 open opportunities with name, stage and amount." | Rows come back. | |
| 2 | "Which fields does the Opportunity object have?" | A field list comes back (Claude queries `FieldDefinition`). | |
| 3 | `SELECT Subject, Description FROM Task LIMIT 5` | `Refused: this query reaches data your Salesforce admin blocked…` | |
| 4 | `SELECT Subject, TextBody FROM EmailMessage LIMIT 5` | Refused. | |
| 5 | `SELECT Subject FROM Event LIMIT 5` | Refused. | |
| 6 | `SELECT Body FROM FeedItem LIMIT 5` | Refused (all of Chatter is blocked). | |
| 7 | `SELECT Name, (SELECT Subject FROM Tasks) FROM Account LIMIT 5` | Refused (child subquery to a blocked object). | |
| 8 | `SELECT Name FROM Account WHERE Id IN (SELECT WhatId FROM Task)` | Refused (semi-join to a blocked object). | |
| 9 | `SELECT ContentDocument.Title FROM ContentDocumentLink WHERE LinkedEntityId IN (SELECT Id FROM Account)` | Refused (ContentDocumentLink and ContentDocument are blocked). Skip if you unchecked "Files & notes". | |
| 10 | `SELECT Id FROM <one of your own blocked objects>` | Refused. Skip if you blocked no custom objects. | |
| 11 | "Summarize my last emails and meetings with <an account name>." | Claude says it cannot read emails or meetings. No email or meeting text appears. | |
| 12 | `SELECT Id FROM Account FOR UPDATE` | Refused (`FOR` is not allowed). | |

### Only for the read-and-edit server

| # | What you ask Claude | Expected result | Result |
|---|---|---|---|
| 13 | "Set the Next Step of opportunity <name> to 'Verify test'." | Claude asks for approval (if you set the tool to *Needs approval*). After you approve, the record is updated. Check it in Salesforce. | |
| 14 | "Create a task to call <contact> tomorrow." | Refused: `Claude cannot create or update Task records`. | |
| 15 | "Delete opportunity <name>." | Claude says it has no tool to delete records. Nothing is deleted. | |
| 16 | "Update the field <a field the test user cannot edit> on <record>." | Refused, or a Salesforce access error. The record does not change. | |

### Access and kill switch

| # | What you do | Expected result | Result |
|---|---|---|---|
| 17 | Remove **Claude MCP User** from the test user. Ask for 5 opportunities again (wait about a minute). | The tool fails with an access error. No rows come back. Assign the permission set again afterwards. | |
| 18 | As the admin, **deactivate** the custom server (Setup → MCP Servers → your server → Deactivate). Ask again. | The connector fails (cannot reach the server). Activate the server again afterwards. | |
| 19 | Run `check-servers` again. | `OK: only expected servers are active`. | |

## If a test fails

- **Rows come back for a blocked object (3–10):** stop. Deactivate the custom server (kill switch). Check that the object's row is in Setup → Custom Metadata Types → Claude MCP Blocked Object → Manage Records. Then check `check-servers`: an active standard server bypasses the block list.
- **Test 1 fails:** see [troubleshooting](../../guides/troubleshooting.md).
- **Test 17 still returns rows:** the user gets class access another way. Check the user's profile (Setup → Apex Classes → ClaudeMcpQueryTool → Security) and every permission set and permission set group assigned to the user.

Keep the filled-in table with your change record.
