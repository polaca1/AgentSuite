# Optional client capability gate

The companion strictly refuses provider dispatch. It does not inspect credentials, invoke models, access sessions, transfer prompts, change accounts, or return mock replies.

`python3 -B client_adapter.py status codex` (or `status opencode`) reports only whether a program exists on PATH and that direct dispatch is unsupported. PATH presence is neither authentication nor connectivity. `dispatch` validates the request envelope, then returns unsupported without provider execution. The dashboard's cooperative local mailbox is the working integration.

Tests: `python3 -B test_client_adapter.py`. The synthetic fixtures test refusal, correlation and safe parsing, not provider functionality.
