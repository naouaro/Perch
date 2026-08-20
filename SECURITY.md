# Security

Perch reads private workplace conversations, holds write-capable tokens, and
lets a language model trigger bounded real-world actions. If you find a way
to make any of that misbehave, please report it privately.

**Report:** GitHub → Security tab → *Report a vulnerability* (private
advisory). Please don't open a public issue for security reports.

**Scope of interest, especially:** prompt-injection paths that reach the
send/booking actions despite the quote-verification gates; anything that
exfiltrates Keychain material; the OAuth loopback flows; SQL construction in
the optional mirror.

**Supported:** the latest commit on `main`.
