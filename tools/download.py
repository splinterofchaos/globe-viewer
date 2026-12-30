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
"""

import subprocess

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
]  # fmt: skip


def fetch(address, user_agent, options=(), *, body=None, progress=False):
    """The bytes at `address`, asked for as `user_agent`.

    `options` are further options of curl's for this request (the query,
    or --output and a path: the bytes then go to that file). `body` is what
    curl reads from standard input, for a request made with `--data-binary
    @-`. `progress` shows curl's progress meter, for a download long enough
    to want one."""
    command = ["curl", *OPTIONS, *([] if progress else ["--no-progress-meter"]), "--user-agent", user_agent, *options, address]
    try:
        return subprocess.run(command, input=body, check=True, stdout=subprocess.PIPE).stdout
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"download failed (curl's exit status {error.returncode}): {address}") from None
