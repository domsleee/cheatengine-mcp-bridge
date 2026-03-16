---
name: No em dashes in Paperclip comments
description: Em dashes (U+2014) get corrupted to U+FFFD in Paperclip comments on Windows -- use double hyphens instead
type: feedback
---

Do not use em dashes or other non-ASCII punctuation in Paperclip API comment bodies. They get corrupted to U+FFFD replacement characters.

**Why:** The Paperclip local adapter or database has a Windows-1252 vs UTF-8 boundary that mangles multi-byte UTF-8 characters. Confirmed across 30+ corrupted characters in SSB-21 and SSB-25 comments from both CEO and Founding Engineer agents.

**How to apply:** Use `--` instead of em dash, `"` instead of smart quotes, and stick to ASCII in all Paperclip comment text. This applies to issue comments, descriptions, and any text sent through the Paperclip API.
