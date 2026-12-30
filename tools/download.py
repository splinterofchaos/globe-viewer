"""The one way the tools here download: curl, with one set of options.

curl, which every current Windows, macOS and Linux has, and not urllib:
Python on Windows builds its trust store from every certificate in the
system store and fails the handshake when one of them has expired, and an
older Python's OpenSSL takes one of the certificates in Wikimedia's chain
for expired.

What curl has to say (a refusal it is waiting out, the error it gave up
on) goes to standard error as it happens, never into the answer. A request
that fails ends the tool with one line naming the address; curl has by then
said why.

Every address asked is Wikimedia's (Wikidata, Commons and their files), and
the requests keep to what Wikimedia asks of a script:

  https://foundation.wikimedia.org/wiki/Policy:Wikimedia_Foundation_User-Agent_Policy
  https://www.mediawiki.org/wiki/API:Etiquette
  https://wikitech.wikimedia.org/wiki/Robot_policy

They name the project and where to reach it, go one at a time, wait out a
refusal for as long as its Retry-After says, wait after an answer that was
slow to come, and take a file no faster than 25 megabits a second.
"""

import subprocess
import time

# Who is asking: the client's name and version, and where to reach whoever
# runs it, as the User-Agent policy has it.
USER_AGENT = "globe-viewer/1.0 (https://github.com/splinterofchaos/globe-viewer)"

# After an answer that took longer than SLOW seconds to come, the next
# request waits REST seconds (the robot policy's figures).
SLOW, REST = 1.0, 5.0

# The options every request is made with.
OPTIONS = [
    # An HTTP error status is a failure, not a page to keep.
    "--fail",
    "--location",
    "--compressed",
    # A refusal (HTTP 429, 5xx) or a timeout is tried again, after as long
    # as the server's Retry-After says, for a quarter of an hour at most.
    "--retry", "8", "--retry-max-time", "900",
    # An attempt is given up when no connection is made in half a minute,
    # or when nothing has come for two minutes: a server that neither
    # answers nor refuses is not waited for without end. There is no limit
    # on the whole transfer, which may be a third of a gigabyte.
    "--connect-timeout", "30", "--speed-limit", "1", "--speed-time", "120",
    # 25 megabits a second, the most the robot policy allows a download.
    "--limit-rate", "3M",
    "--user-agent", USER_AGENT,
]  # fmt: skip

# The time before which the next request is not made.
_not_before = 0.0


def fetch(address, options=(), *, body=None, progress=False):
    """The bytes at `address`.

    `options` are further options of curl's for this request (the query,
    or --output and a path: the bytes then go to that file). `body` is what
    curl reads from standard input, for a request made with `--data-binary
    @-`. `progress` shows curl's progress meter, for a download long enough
    to want one."""
    global _not_before
    command = ["curl", *OPTIONS, *([] if progress else ["--no-progress-meter"]), *options, address]
    time.sleep(max(0.0, _not_before - time.monotonic()))
    began = time.monotonic()
    try:
        return subprocess.run(command, input=body, check=True, stdout=subprocess.PIPE).stdout
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"download failed (curl's exit status {error.returncode}): {address}") from None
    finally:
        # A file's time is its size, not the server's trouble.
        ended = time.monotonic()
        _not_before = ended + (REST if not progress and ended - began > SLOW else 0.0)
