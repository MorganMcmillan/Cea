# Generate strict C99

Cea's output is meant to be read and to compile anywhere, so it is strict C99 rather than GNU C. Cea therefore lowers block expressions and infers types itself, instead of relying on statement expressions (`({ ... })`) or `__auto_type`.
