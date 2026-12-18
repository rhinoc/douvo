---
type: changed
---

Speed up AI post-processing by caching the static local MLX system-prompt KV prefix, moving per-utterance dynamic context to the user prompt, and pre-warming remote LLM connections when recording starts.
