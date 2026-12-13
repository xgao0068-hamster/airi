#!/usr/bin/env python3
"""Remove comments and string literals from Lua, TypeScript, or Rust source.

Usage: strip-code.py <lua|ts|rust> <file>
It prints the remaining code. Each removed character becomes a space.
Line breaks stay, so line numbers match the input.
"""
import sys


def blank(text):
    return ''.join('\n' if c == '\n' else ' ' for c in text)


def long_bracket(src, i):
    """Return the closing marker for a Lua long bracket that starts at i, or None."""
    if src[i] != '[':
        return None
    j = i + 1
    while j < len(src) and src[j] == '=':
        j += 1
    if j < len(src) and src[j] == '[':
        return ']' + '=' * (j - i - 1) + ']'
    return None


def strip(lang, src):
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        nxt = src[i + 1] if i + 1 < n else ''
        # Comments.
        if lang == 'lua' and c == '-' and nxt == '-':
            close = long_bracket(src, i + 2)
            if close:
                end = src.find(close, i + 2)
                end = n if end < 0 else end + len(close)
            else:
                end = src.find('\n', i)
                end = n if end < 0 else end
            out.append(blank(src[i:end]))
            i = end
            continue
        if lang in ('ts', 'rust') and c == '/' and nxt == '/':
            end = src.find('\n', i)
            end = n if end < 0 else end
            out.append(blank(src[i:end]))
            i = end
            continue
        if lang in ('ts', 'rust') and c == '/' and nxt == '*':
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if lang == 'rust' and src.startswith('/*', j):
                    depth += 1
                    j += 2
                elif src.startswith('*/', j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            out.append(blank(src[i:j]))
            i = j
            continue
        # Lua long strings.
        if lang == 'lua' and c == '[':
            close = long_bracket(src, i)
            if close:
                end = src.find(close, i)
                end = n if end < 0 else end + len(close)
                out.append(blank(src[i:end]))
                i = end
                continue
        # Rust raw strings: r"...", r#"..."#, br"...".
        if lang == 'rust' and c in 'rb' and (i == 0 or not (src[i - 1].isalnum() or src[i - 1] == '_')):
            j = i + 1
            if c == 'b' and j < n and src[j] == 'r':
                j += 1
            if src[j - 1] == 'r':
                hashes = 0
                while j < n and src[j] == '#':
                    hashes += 1
                    j += 1
                if j < n and src[j] == '"':
                    close = '"' + '#' * hashes
                    end = src.find(close, j + 1)
                    end = n if end < 0 else end + len(close)
                    out.append(blank(src[i:end]))
                    i = end
                    continue
        # Rust char literals. A lifetime such as 'a has no closing quote.
        if lang == 'rust' and c == "'":
            j = i + 1
            if j < n and src[j] == '\\':
                j += 2
                while j < n and src[j] != "'" and src[j] != '\n':
                    j += 1
            else:
                j += 1
            if j < n and src[j] == "'":
                out.append(blank(src[i:j + 1]))
                i = j + 1
                continue
            out.append(c)
            i += 1
            continue
        # Quoted strings.
        quotes = '"\'' if lang == 'lua' else '"\'`' if lang == 'ts' else '"'
        if c in quotes:
            j = i + 1
            while j < n:
                if src[j] == '\\':
                    j += 2
                    continue
                if src[j] == c:
                    break
                if src[j] == '\n' and c != '`' and lang != 'rust':
                    break
                j += 1
            end = min(j + 1, n)
            out.append(blank(src[i:end]))
            i = end
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ('lua', 'ts', 'rust'):
        sys.stderr.write('usage: strip-code.py <lua|ts|rust> <file>\n')
        return 2
    with open(sys.argv[2], encoding='utf-8', errors='replace') as f:
        sys.stdout.write(strip(sys.argv[1], f.read()))
    return 0


sys.exit(main())
