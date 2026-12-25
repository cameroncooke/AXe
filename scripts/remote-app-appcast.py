#!/usr/bin/python3
"""Writes the appcast the AXe app reads to find its updates: one item, the release being made.

    scripts/remote-app-appcast.py --version 1.0 --build 2.4.0.1 --archive AXe.dmg \
        --url https://github.com/cameroncooke/AXe/releases/download/v2.4.0/AXe.dmg \
        --sign-update <Sparkle's sign_update> --key-file <private key> [--notes notes.md] --out appcast.xml

The archive is signed with the EdDSA key whose public half is inside every copy of the app, so an app
only installs what this script signed. The appcast is published as an asset of the latest release;
the app asks for https://github.com/cameroncooke/AXe/releases/latest/download/appcast.xml.
"""

import argparse
import html
import re
import subprocess
import sys
from email.utils import formatdate
from pathlib import Path

MINIMUM_SYSTEM = '14.0'


def notes_html(markdown):
    """The few kinds of line a changelog section has, as the HTML Sparkle shows: headings, bullets, paragraphs."""
    def inline(text):
        text = html.escape(text, quote=False)
        text = re.sub(r'\[([^\]]+)\]\((https?://[^)\s]+)\)', r'<a href="\2">\1</a>', text)
        text = re.sub(r'`([^`]+)`', r'<code>\1</code>', text)
        return re.sub(r'\*\*([^*]+)\*\*', r'<b>\1</b>', text)

    out, in_list, code = [], False, None
    for line in markdown.splitlines():
        line = line.rstrip()
        if line.lstrip().startswith('```'):
            # A fenced block: the commands of a release note, kept as they were typed.
            if code is None:
                code = []
            else:
                out.append('<pre>' + html.escape('\n'.join(code), quote=False) + '</pre>')
                code = None
            continue
        if code is not None:
            code.append(line)
            continue
        bullet = re.match(r'\s*[-*] (.*)', line)
        if bullet:
            if not in_list:
                out.append('<ul>')
                in_list = True
            out.append(f'<li>{inline(bullet.group(1))}</li>')
            continue
        if in_list and line.startswith('  ') and line.strip():
            # A bullet that runs on to the next line.
            out[-1] = out[-1][:-5] + ' ' + inline(line.strip()) + '</li>'
            continue
        if in_list:
            out.append('</ul>')
            in_list = False
        heading = re.match(r'(#{1,6}) (.*)', line)
        if heading:
            out.append(f'<h3>{inline(heading.group(2))}</h3>')
        elif line.strip():
            out.append(f'<p>{inline(line.strip())}</p>')
    if in_list:
        out.append('</ul>')
    return '\n'.join(out)


def signature(sign_update, key_file, archive):
    """What `sign_update` prints: sparkle:edSignature="…" length="…"."""
    printed = subprocess.run([sign_update, '--ed-key-file', key_file, archive], capture_output=True, text=True)
    if printed.returncode:
        sys.exit('sign_update failed: ' + printed.stderr.strip())
    found = re.search(r'sparkle:edSignature="([A-Za-z0-9+/=]+)" length="(\d+)"', printed.stdout)
    if not found:
        sys.exit('sign_update printed no signature: ' + printed.stdout.strip())
    return found.group(1), int(found.group(2))


def release_notes(markdown):
    """The notes of a GitHub release without its own heading and what follows them there: how to install axe."""
    kept = []
    for line in markdown.splitlines():
        if re.match(r'##\s+Installation\s*$', line):
            break
        if re.match(r"##\s+What's Changed\s*$", line):
            continue
        kept.append(line)
    # A rule separates the notes from the installation steps.
    while kept and kept[-1].strip() in ('', '---'):
        kept.pop()
    return '\n'.join(kept).strip()


def appcast(version, build, url, ed_signature, length, notes='', date=None):
    """`version` is the app's own, which people see; `build` is what the app compares, and what its
    CFBundleVersion says: the version of the axe inside and one more number."""
    if not re.fullmatch(r'\d+\.\d+(\.\d+)?', version):
        sys.exit(f'{version} is not a version the app shows: two or three numbers, such as 1.0.')
    if not re.fullmatch(r'\d+\.\d+\.\d+\.\d+', build):
        sys.exit(f'{build} is not a build number: the version of the axe inside and one more number, such as 2.4.0.1.')
    if not url.startswith('https://'):
        sys.exit('The archive must be served over https.')
    notes = release_notes(notes)
    description = f'\n            <description><![CDATA[{notes_html(notes)}]]></description>' if notes else ''
    return f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel>
        <title>AXe</title>
        <item>
            <title>AXe {version}</title>
            <pubDate>{date or formatdate(usegmt=True)}</pubDate>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>{description}
            <enclosure url="{html.escape(url, quote=True)}" sparkle:edSignature="{ed_signature}" length="{length}" type="application/octet-stream"/>
        </item>
    </channel>
</rss>
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--version', required=True)
    parser.add_argument('--build', required=True)
    parser.add_argument('--archive', required=True)
    parser.add_argument('--url', required=True)
    parser.add_argument('--sign-update', required=True)
    parser.add_argument('--key-file', required=True)
    parser.add_argument('--notes')
    parser.add_argument('--out', required=True)
    args = parser.parse_args()
    ed_signature, length = signature(args.sign_update, args.key_file, args.archive)
    notes = Path(args.notes).read_text() if args.notes else ''
    Path(args.out).write_text(appcast(args.version, args.build, args.url, ed_signature, length, notes))


if __name__ == '__main__':
    main()
