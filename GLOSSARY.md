# Cea

A language with indentation-based syntax that translates to C.

## Language

**Foreign name**:
A function, type, value or macro that Cea code uses but does not declare, because it comes from a C header.
_Avoid_: External symbol, unknown identifier

**Method**:
A function declared inside a struct and called on an instance of it with `\`. Every method has a **self**.

**Self**:
The instance a **method** was called on, written `@`.
_Avoid_: this, receiver
