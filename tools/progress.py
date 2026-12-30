"""What a tool of the build says while it works.

A first build downloads over a gigabyte and takes minutes, most of them in
a few long loops. Each tool says what it is about to do and from where, and
in a long loop how far it has come, every few seconds: whoever is waiting
can see what for.
"""

import time

# A loop says how far it has come this often, in seconds.
EVERY = 5.0


def say(text):
    """One line, shown at once (a build's output is not a terminal, and
    Python would otherwise keep it until the tool ends)."""
    print(text, flush=True)


class Count:
    """How far a loop of `total` steps has come: `what` names the steps
    ("flags", "tiles"). Call `one` after each step."""

    def __init__(self, what, total):
        self.what, self.total, self.done = what, total, 0
        self.began = self.said = time.monotonic()

    def one(self):
        self.done += 1
        now = time.monotonic()
        if self.done == self.total or now - self.said >= EVERY:
            self.said = now
            say(f"  {self.done} of {self.total} {self.what}, {now - self.began:.0f} s")
