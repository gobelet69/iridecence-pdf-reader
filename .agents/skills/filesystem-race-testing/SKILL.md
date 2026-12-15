---
name: filesystem-race-testing
description: Test `getattrlistbulk`/`fstatat` against concurrent edits, symlinks, permissions, and cycles.
---

# filesystem-race-testing

Verify `dev+ino` cycle tracking, `chmod 000` dirs, `O_CLOEXEC`, hard links, mtime/same-size edits, and differential parity with `FileManager`.
