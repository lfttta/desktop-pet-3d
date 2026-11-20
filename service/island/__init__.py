"""Island metric collection package.

The public surface is deliberately small: the command layer in
``service/features/island.py`` imports :mod:`sampler` and :mod:`balance`, and
everything below that is free to move. Splitting the former single module let
the segment contracts (:mod:`segments`) stay free of ctypes, so the rules the
capsule depends on can be tested on any platform.
"""
