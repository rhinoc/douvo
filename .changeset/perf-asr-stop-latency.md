---
type: changed
---

Reduce post-stop ASR wait by using a two-stage Doubao Web quiet-completion timer (1.5s initial safety timeout, 0.35s post-result debounce), firing ASR finish before saving debug audio, shortening Android tail silence to 200ms, and burst-flushing trailing frames on stop.
