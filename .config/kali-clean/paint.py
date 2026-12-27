#!/usr/bin/env python3
"""paint.py TOOL [ARGS...] — run a tool with colour on the parts that matter.

The tool keeps the terminal, so its keys, questions, Ctrl+C and Ctrl+Z work as without
this. Only what it prints passes through here, line by line, coloured by the rules in
paint/. Output that goes to a file or a pipe is not touched, and the exit status, or the
signal that ended the tool, is its own.
"""

import fcntl
import os
import pty
import re
import select
import signal
import sys
import termios

RULES = os.path.join(os.path.dirname(os.path.realpath(__file__)), 'paint')
CODES = {'bold': '1', 'dark': '2', 'red': '31', 'green': '32', 'yellow': '33', 'white': '37'}


def load(tool):
    """[(regex, [code of the whole match, code of group 1, ...])] from paint/TOOL."""
    name = tool if tool in ('nmap', 'dig') else 'impacket'
    rules, regex = [], None
    with open(os.path.join(RULES, name), encoding='utf-8') as fh:
        for line in fh:
            key, _, value = line.rstrip('\n').partition('=')
            if key == 'regexp':
                regex = re.compile(value)
            elif key == 'colours' and regex:
                codes = [';'.join(CODES[w] for w in words.split() if w in CODES)
                         for words in value.split(',')]
                rules.append((regex, codes[:regex.groups + 1]))
    return rules


def paint(raw, rules):
    """The line with its colours; where rules overlap, the later one wins."""
    if len(raw) > 4000 or b'\x1b' in raw:
        return raw
    text = raw.decode('utf-8', 'surrogateescape')
    codes = [''] * len(text)
    for regex, colours in rules:
        for match in regex.finditer(text):
            for group, code in enumerate(colours):
                start, end = match.span(group)
                if code and start >= 0:
                    codes[start:end] = [code] * (end - start)
    out, now = [], ''
    for char, code in zip(text, codes):
        if code != now:
            out.append('\x1b[0m' if not code else '\x1b[0;%sm' % code)
            now = code
        out.append(char)
    if now:
        out.append('\x1b[0m')
    return ''.join(out).encode('utf-8', 'surrogateescape')


def show(data):
    try:
        while data:
            data = data[os.write(1, data):]
    except OSError:
        pass        # the terminal is gone; the tool still runs to its end


def relay(master, child, rules):
    """Pass on what the tool prints until it has ended."""
    line, shown = b'', False        # shown: the start of this line is on the screen already
    while True:
        ready = select.select([master, child], [], [], 0.05 if line else None)[0]
        if not ready:               # a question or a progress line: show it as it is
            show(line)
            line, shown = b'', True
            continue
        if master not in ready:
            break
        try:
            data = os.read(master, 65536)
        except OSError:
            break
        *lines, line = (line + data).split(b'\n')
        for full in lines:
            show((full if shown else paint(full, rules)) + b'\n')
            shown = False
    show(line if shown else paint(line, rules))


def main():
    command = sys.argv[1:]
    if not command:
        sys.exit(__doc__.strip())
    try:
        size = fcntl.ioctl(1, termios.TIOCGWINSZ, b'\0' * 8)     # fails unless it is a terminal
        rules = load(os.path.basename(command[0]))
        master, slave = pty.openpty()
    except (OSError, re.error):
        os.execvp(command[0], command)
    mode = termios.tcgetattr(slave)
    mode[1] &= ~termios.OPOST       # the real terminal turns \n into \r\n
    termios.tcsetattr(slave, termios.TCSANOW, mode)
    fcntl.ioctl(slave, termios.TIOCSWINSZ, size)
    # Ctrl+C and Ctrl+\ reach the tool as well; it decides, and its last words are still shown.
    for number in (signal.SIGINT, signal.SIGQUIT):
        signal.signal(number, lambda *_: None)
    pid = os.fork()
    if pid == 0:
        os.dup2(slave, 1)
        try:
            os.execvp(command[0], command)
        except OSError as error:
            os.write(2, ('%s: %s\n' % (command[0], error.strerror)).encode())
            os._exit(127)
    os.close(slave)
    relay(master, os.pidfd_open(pid), rules)
    status = os.waitpid(pid, 0)[1]
    if os.WIFSIGNALED(status):      # end the same way, so that a loop around the tool ends too
        signal.signal(os.WTERMSIG(status), signal.SIG_DFL)
        os.kill(os.getpid(), os.WTERMSIG(status))
    sys.exit(os.waitstatus_to_exitcode(status))


if __name__ == '__main__':
    main()
