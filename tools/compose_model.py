# Standalone model of the planned GML-only Hangul (dubeolsik) composer for Mirklurk name input.
# Data is kept in ASCII string tables read with string_pos / string_char_at on purpose, so that
# the same tables can be pasted into GML (no arrays are written, no Hangul literals are needed).
# Run: python -I -X utf8 tools/compose_model.py   (self-test; exit code 0 = all passed)
import sys

# ---- tables (index = jamo number in Unicode composition order) ----------------------------
# initial (choseong) 19: g gg n d dd r m b bb s ss ng j jj ch k t p h  <- keys
KEY_L = "rRseEfaqQtTdwWczxvg"
# single vowel keys -> vowel index (jungseong 21): ㅏ0 ㅐ1 ㅑ2 ㅒ3 ㅓ4 ㅔ5 ㅕ6 ㅖ7 ㅗ8 ㅘ9 ㅙ10 ㅚ11
# ㅛ12 ㅜ13 ㅝ14 ㅞ15 ㅟ16 ㅠ17 ㅡ18 ㅢ19 ㅣ20.  Keys k o i O j p u P h y n b m l.
KEY_V = "koiOjpuPhynbml"
VAL_V = [0, 1, 2, 3, 4, 5, 6, 7, 8, 12, 13, 17, 18, 20]
# L index -> T index (jongseong 1..27, 0 = cannot be a final), stored as chr(48 + value)
L2T = [1, 2, 4, 7, 0, 8, 16, 17, 0, 19, 20, 21, 22, 0, 23, 24, 25, 26, 27]
# T index (1..27) -> L index when the final moves to the next syllable (-1 none); doubles split below
T2L = [-1, 0, 1, -1, 2, -1, -1, 3, 5, -1, -1, -1, -1, -1, -1, -1, 6, 7, -1, 9, 10, 11, 12, 14, 15, 16, 17, 18]
# double finals: T -> (first T, second T)
T_SPLIT = {3: (1, 19), 5: (4, 22), 6: (4, 27), 9: (8, 1), 10: (8, 16), 11: (8, 17), 12: (8, 19),
           13: (8, 25), 14: (8, 26), 15: (8, 27), 18: (17, 19)}
T_JOIN = {v: k for k, v in T_SPLIT.items()}
# vowel combos: (first V, second V) -> V
V_JOIN = {(8, 0): 9, (8, 1): 10, (8, 20): 11, (13, 4): 14, (13, 5): 15, (13, 20): 16, (18, 20): 19}
V_SPLIT = {v: k[0] for k, v in V_JOIN.items()}
# compat jamo (U+3131..): consonant by L index, offset from U+3131
L2COMPAT = [0, 1, 3, 6, 7, 8, 16, 17, 18, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29]
SYL0 = 0xAC00
CONS0, CONS1 = 0x3131, 0x314E   # lone consonants
VOW0, VOW1 = 0x314F, 0x3163     # lone vowels (same order as V index)


def lone_cons_to_L(cp):
    return L2COMPAT.index(cp - CONS0) if (cp - CONS0) in L2COMPAT else -1


class Composer:
    """text = current string; 'live' = the text that our last modification produced.
    A syllable is only edited while text == live (so a click, mode toggle or foreign edit
    freezes the previous syllable, like a committed IME composition)."""

    def __init__(self, maxlen=38):
        self.text = ""
        self.live = None
        self.hangul = True
        self.maxlen = maxlen

    # -- helpers
    @staticmethod
    def _syl(l, v, t):
        return chr(SYL0 + (l * 21 + v) * 28 + t)

    def _tail(self):
        """(prefix, kind, data) of the live last char. kind: 'none','syl','cons','vow'."""
        if self.live is None or self.text != self.live or not self.text:
            return self.text, "none", None
        cp = ord(self.text[-1])
        if SYL0 <= cp <= SYL0 + 11171:
            s = cp - SYL0
            return self.text[:-1], "syl", (s // 588, (s % 588) // 28, s % 28)
        if CONS0 <= cp <= CONS1 and lone_cons_to_L(cp) >= 0:
            return self.text[:-1], "cons", lone_cons_to_L(cp)
        if VOW0 <= cp <= VOW1:
            return self.text[:-1], "vow", cp - VOW0
        return self.text, "none", None

    def _set(self, text):
        # length guard: a change that would exceed the limit is dropped (merging into the last
        # syllable never grows the string, so it is still possible at the limit)
        if len(text) > self.maxlen:
            return False
        self.text = text
        self.live = text
        return True

    # -- public
    def toggle(self):
        self.hangul = not self.hangul
        self.live = None

    def click(self):
        self.live = None

    def raw(self, ch):
        if ord(ch) < 32:
            return
        if len(self.text) + 1 > self.maxlen:
            return
        self.text += ch
        self.live = None

    def key(self, ch):
        """One Latin character as delivered by the runtime (case = shift state)."""
        if not self.hangul or not ch.isascii() or not ch.isalpha():
            return self.raw(ch)
        l = KEY_L.find(ch)
        if l < 0:
            l = KEY_L.find(ch.lower())  # shifted letters that have no shifted jamo
        v = KEY_V.find(ch)
        if v < 0:
            v = KEY_V.find(ch.lower())
        if l >= 0:
            return self._consonant(l)
        if v >= 0:
            return self._vowel(VAL_V[v])
        return self.raw(ch)

    def _consonant(self, l):
        pre, kind, d = self._tail()
        t = L2T[l]
        if kind == "syl":
            L, V, T = d
            if T == 0 and t > 0:
                return self._set(pre + self._syl(L, V, t))
            if T > 0 and t > 0 and (T, t) in T_JOIN:
                return self._set(pre + self._syl(L, V, T_JOIN[(T, t)]))
        return self._append(chr(CONS0 + L2COMPAT[l]))

    def _vowel(self, v):
        pre, kind, d = self._tail()
        if kind == "cons":
            return self._set(pre + self._syl(d, v, 0))
        if kind == "vow":
            if (d, v) in V_JOIN:
                return self._set(pre + chr(VOW0 + V_JOIN[(d, v)]))
        if kind == "syl":
            L, V, T = d
            if T == 0:
                if (V, v) in V_JOIN:
                    return self._set(pre + self._syl(L, V_JOIN[(V, v)], 0))
            else:
                if T in T_SPLIT:
                    keep, mv = T_SPLIT[T]
                    nl = T2L[mv]
                    new = self._syl(L, V, keep) + self._syl(nl, v, 0)
                else:
                    new = self._syl(L, V, 0) + self._syl(T2L[T], v, 0)
                return self._set(pre + new)
        return self._append(chr(VOW0 + v))

    def _append(self, c):
        pre, kind, d = self._tail()
        # appending starts a new live char; the old text stays as is
        if len(self.text) + 1 > self.maxlen:
            return False
        self.text += c
        self.live = self.text
        return True

    def backspace(self):
        if not self.text:
            return
        cp = ord(self.text[-1])
        pre = self.text[:-1]
        new = pre
        keep = False   # True when a smaller composed char replaces the last one
        if self.live is not None and self.live == self.text:
            if SYL0 <= cp <= SYL0 + 11171:
                s = cp - SYL0
                L, V, T = s // 588, (s % 588) // 28, s % 28
                keep = True
                if T:
                    T = T_SPLIT[T][0] if T in T_SPLIT else 0
                    new = pre + self._syl(L, V, T)
                elif V in V_SPLIT:
                    new = pre + self._syl(L, V_SPLIT[V], 0)
                else:
                    new = pre + chr(CONS0 + L2COMPAT[L])
            elif VOW0 <= cp <= VOW1 and (cp - VOW0) in V_SPLIT:
                keep = True
                new = pre + chr(VOW0 + V_SPLIT[cp - VOW0])
        self.text = new
        # a smaller composed char stays editable; once the char is gone the earlier text is committed
        self.live = new if keep else None

    def type(self, keys):
        for ch in keys:
            if ch == "\b":
                self.backspace()
            elif ch == "\t":
                self.toggle()
            elif ch == "\r":
                self.click()
            else:
                self.key(ch)
        return self.text


def typed(keys, **kw):
    c = Composer(**kw)
    return c.type(keys)


CASES = [
    # (keys, expected, note)   keys: Latin chars as the runtime delivers them; \b backspace, \t mode toggle, \r click
    ("gksrmf", "한글", "han-geul"),
    ("rkqt", "값", "double final"),
    ("rkqtk", "갑사", "double final splits on a vowel"),
    ("gksk", "하나", "single final moves to the next syllable"),
    ("rkr", "각", ""),
    ("rkrr", "각ㄱ", "no double-final combo for g+g"),
    ("rhk", "과", "o+a = wa"),
    ("dnj", "워", ""),
    ("dml", "의", ""),
    ("dhl", "외", ""),
    ("ghk", "화", ""),
    ("ghksk", "화나", ""),
    ("dkfk", "아라", ""),
    ("dkfr", "앍", "r+g = lg"),
    ("dkfrk", "알가", "lg splits: first stays, second moves"),
    ("Rkr", "깍", "shift R = gg"),
    ("RkR", "깎", "gg as a final"),
    ("RkRk", "까까", "gg final moves whole"),
    ("Qk", "빠", ""),
    ("QkQ", "빠ㅃ", "bb cannot be a final"),
    ("ok", "ㅐㅏ", "ae then a: no combo"),
    ("O", "ㅒ", "shift O"),
    ("P", "ㅖ", "shift P"),
    ("rO", "걔", ""),
    ("rP", "계", ""),
    ("A", "ㅁ", "uppercase letter without a shifted jamo = plain jamo"),
    ("K", "ㅏ", ""),
    ("rr", "ㄱㄱ", "lone jamo"),
    ("kk", "ㅏㅏ", ""),
    ("hk", "ㅘ", "lone vowel combination"),
    ("hkk", "ㅘㅏ", ""),
    ("rk", "가", ""),
    ("dkssudgktpdy", "안녕하세요", "annyeonghaseyo"),
    ("qkfdj", "발어", ""),
    ("rlaqkq", "김밥", ""),
    ("gks 1rk", "한 1가", "space and digit end the composition"),
    ("gk1k", "하1ㅏ", ""),
    # backspace is jamo-wise
    ("rkqt\b", "갑", "lps -> lp"),
    ("rkqt\b\b", "가", ""),
    ("rkqt\b\b\b", "ㄱ", ""),
    ("rkqt\b\b\b\b", "", ""),
    ("ghk\b", "호", "wa -> o"),
    ("ghkd\b", "화", ""),
    ("gksrmf\b", "한그", ""),
    ("gksrmf\b\b", "한ㄱ", ""),
    ("hk\b", "ㅗ", "lone wa -> o"),
    ("rk\bk", "가", "g,a, backspace, a -> ga again"),
    ("rkr\bk", "가ㅏ", "ga+g, bs -> ga, then a: no combo -> new lone a"),
    ("gksk\bk", "하나", "backspace re-opens the last syllable"),
    # mode and click
    ("gk\tabc\tgk", "하abc하", "English and back"),
    ("gk\tk", "하k", ""),
    ("rk\tk\tk", "가kㅏ", ""),
    ("rk\t\tk", "가ㅏ", "toggling commits the syllable"),
    ("gk\rs", "하ㄴ", "click commits"),
    ("gksrmf\b\b\b", "한", "jamo-wise down to nothing, the earlier syllable stays"),
    ("gksrmf\b\b\b\b", "", "an earlier (committed) syllable is deleted whole"),
    ("rk\rk\b", "가", "new lone vowel is removed first"),
    ("rk\r\b", "", "committed syllable deleted whole"),
]


def selftest():
    bad = 0
    for keys, want, note in CASES:
        got = typed(keys)
        if got != want:
            bad += 1
            print("FAIL %r: got %r want %r  (%s)" % (keys, got, want, note))
    # length limit (maxlen 2)
    c = Composer(maxlen=2)
    steps = [("rkrk", "가가"), ("r", "가각"), ("r", "가각"), ("k", "가각")]
    for keys, want in steps:
        c.type(keys)
        if c.text != want:
            bad += 1
            print("FAIL limit", keys, repr(c.text), repr(want))
    # the 2 syllables at the limit: ga,ga then 'r' merges, 'r' (new lone) blocked, 'k' (split) blocked
    total = len(CASES) + len(steps)
    if bad:
        print("compose.py: %d of %d FAILED" % (bad, total))
        sys.exit(1)
    print("compose.py: %d checks passed" % total)


if __name__ == "__main__":
    selftest()
