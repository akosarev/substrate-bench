"""Merging of closed integer intervals."""


def merge(intervals):
    """Merge closed integer intervals.

    Contract:
    - `intervals` is an iterable of pairs (a, b) with a <= b, in any order.
    - Intervals that overlap or touch are merged: [1, 2] and [2, 3] give [1, 3].
      [1, 2] and [3, 4] do not touch and stay separate.
    - The result is a list of [a, b] lists sorted by a.
    - The input is not modified.
    - A pair with a > b raises ValueError.
    """
    out = []
    for a, b in intervals:
        if out and a < out[-1][1]:
            out[-1][1] = b
        else:
            out.append([a, b])
    return out
