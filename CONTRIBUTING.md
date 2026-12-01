# Contributing

Thanks for helping keep this guide current. Both Claude and Salesforce change every month, so the most useful contributions are small and specific.

## Report a change in a product

Open an issue with:

- the guide and step (for example *guides/1-official-connector.md, Create the External Client App, step 7*),
- what you see now: the exact menu path or label, and a screenshot with your org's details removed,
- your Salesforce edition and release, or your Claude plan.

## Report a way past the guard

Don't open a public issue. Follow [SECURITY.md](SECURITY.md).

## Change code or docs

1. Fork the repo and create a branch.
2. Run the tests (Python 3.9 or later, standard library only; Node.js runs the wizard tests, PowerShell 7 the PowerShell script test):
   ```bash
   python3 -m unittest discover -s tests -v
   ```
3. For changes to the Apex classes: deploy to a Developer Edition org or a sandbox with `template/scripts/deploy.sh`, and include the Apex test results in the pull request. Never test in production.
4. If you change `docs/presets.json`, run `python3 tools/generate_rows.py` to update the block-list rows and the wizard.
5. Keep the writing style: short sentences, exact menu paths, a Verify and a Rollback step in every guide.

By contributing, you agree that your contribution is licensed under the [MIT License](LICENSE).
