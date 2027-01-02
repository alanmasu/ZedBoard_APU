#!/usr/bin/env python3
"""Assembles a .shader source file into a .hex word stream for APU shader
memory, using isa.yaml as the instruction encoding spec.

Usage:
    python3 assembler.py path/to/program.shader [-o path/to/program.hex]
"""

import argparse
import re
import sys
from pathlib import Path

from encoder import encode_instruction, parse_instruction
from isa import ISA, AssemblerError
from preprocessor import preprocess


def shader_name(source_path):
    """Returns the name of the shader, its file name without extension, as a C identifier.
    Every name of the generated headers starts with it, so that one program can include
    the headers of several shaders."""
    return re.sub(r"\W", "_", source_path.stem)


def write_if_changed(path, text):
    """Writes text to path only if the file is missing or holds something else, so that
    what includes it is not rebuilt for nothing (the move-if-change of GCC, the filechk
    of Kbuild). Returns True if it wrote the file."""
    if path.exists() and path.read_text() == text:
        return False
    path.write_text(text)
    return True


def report(path, written, what):
    """Prints whether a file was written or left as it was."""
    if written:
        print(f"[+] {what} written to {path}")
    else:
        print(f"[=] {path} unchanged")


def c_header(source_path, params, words):
    """Returns a C header with the words to write in shader_mem, their number, and the
    position in param_mem of every `.param`, all prefixed with the name of the shader."""
    name = shader_name(source_path)
    prefix = name.upper()
    guard = f"{prefix}_H"
    lines = [
        f"#ifndef {guard}",
        f"#define {guard}",
        f"/* generated from {source_path.name} -- do not hand-edit */",
        "",
        "/* the Linux driver includes it too: there linux/types.h defines uint32_t */",
        "#ifdef __KERNEL__",
        "#include <linux/types.h>",
        "#else",
        "#include <stdint.h>",
        "#endif",
        "",
        "/* words to write in shader_mem, 4 per instruction */",
        f"#define {prefix}_LEN {len(words)}",
        f"static const uint32_t {name}_words[{prefix}_LEN] = {{",
    ]
    for i in range(0, len(words), 4):
        row = ", ".join(f"0x{w:08x}" for w in words[i:i + 4])
        lines.append(f"    {row},")
    lines.append("};")
    lines.append("")
    lines.append("/* positions in param_mem read by the shader */")
    for param, offset in params:
        lines.append(f"#define {prefix}_{param} {offset}")
    lines.append("")
    lines.append(f"#endif /* {guard} */")
    return "\n".join(lines) + "\n"


def sv_header(source_path, params, words):
    """Returns a SystemVerilog header with the same content as c_header(), as localparams,
    for a testbench that includes it inside a module."""
    prefix = shader_name(source_path).upper()
    guard = f"{prefix}_SVH"
    lines = [
        f"`ifndef {guard}",
        f"`define {guard}",
        f"// generated from {source_path.name} -- do not hand-edit",
        "",
        "// words to write in shader_mem, 4 per instruction",
        f"localparam int {prefix}_LEN = {len(words)};",
        f"localparam logic [31:0] {prefix}_WORDS [{prefix}_LEN] = '{{",
    ]
    rows = []
    for i in range(0, len(words), 4):
        rows.append("    " + ", ".join(f"32'h{w:08x}" for w in words[i:i + 4]))
    # SystemVerilog accepts no comma after the last element
    lines.append(",\n".join(rows))
    lines.append("};")
    lines.append("")
    lines.append("// positions in param_mem read by the shader")
    for param, offset in params:
        lines.append(f"localparam int {prefix}_{param} = {offset};")
    lines.append("")
    lines.append(f"`endif // {guard}")
    return "\n".join(lines) + "\n"


def assemble(source_path, isa_path, min_param_offset=0):
    """Returns (words, instructions, params):
      - instructions: the flattened (line_no, text) list after
        .define/.param/.macro resolution -- exposed so the CLI can
        optionally dump it for inspection/debugging.
      - params: (name, offset) list from this shader's `.param` directives
        -- exposed so the CLI can emit a firmware-side offset manifest.
    """
    isa = ISA(isa_path)
    with open(source_path, "r") as f:
        lines = f.readlines()

    instructions, params = preprocess(lines, min_param_offset=min_param_offset)

    words = []
    for line_no, text in instructions:
        mnemonic, field_values = parse_instruction(text, line_no)
        words.extend(encode_instruction(isa, mnemonic, field_values, line_no))
    return words, instructions, params


def main():
    parser = argparse.ArgumentParser(description="Assemble an APU shader source file into a .hex word stream.")
    parser.add_argument("source", help="Path to the .shader source file")
    parser.add_argument("-o", "--output", help="Output .hex path (default: alongside source, same name)")
    parser.add_argument(
        "--isa",
        default=str(Path(__file__).parent / "isa.yaml"),
        help="Path to isa.yaml (default: alongside this script)",
    )
    parser.add_argument(
        "--emit-flat",
        nargs="?",
        const=True,
        default=None,
        metavar="PATH",
        help="Also write the flattened instruction list (.define/.macro resolved, "
        "pre-encoding) to PATH (default: alongside source, .flat extension)",
    )
    parser.add_argument(
        "--min-param-offset",
        type=lambda s: int(s, 0),
        default=0,
        help="Force .param allocation to start no lower than this offset -- for a shader "
        "with no LOAD instruction of its own that still needs to avoid a range another "
        "cooperating shader writes directly (e.g. LOAD's fixed 0-127 grain region, written "
        "by firmware, not by that other shader's own .params)",
    )
    parser.add_argument(
        "--emit-params",
        nargs="?",
        const=True,
        default=None,
        metavar="PATH",
        help="Also write a C header with the assembled word array, its length and one #define per "
        ".param offset, all prefixed with the shader name, for firmware to include directly "
        "(default: alongside source, .h extension)",
    )
    parser.add_argument(
        "--emit-svh",
        nargs="?",
        const=True,
        default=None,
        metavar="PATH",
        help="Also write a SystemVerilog header with the same content as --emit-params, as "
        "localparams, for testbenches (default: alongside source, .svh extension)",
    )
    args = parser.parse_args()

    source_path = Path(args.source)
    output_path = Path(args.output) if args.output else source_path.with_suffix(".hex")

    try:
        words, instructions, params = assemble(source_path, args.isa, min_param_offset=args.min_param_offset)
    except AssemblerError as e:
        print(f"[!] {source_path}: {e}", file=sys.stderr)
        sys.exit(1)

    # Always written: it is the file make looks at to know when the shader was last assembled
    with open(output_path, "w") as f:
        for w in words:
            f.write(f"{w:08x}\n")

    print(f"[+] {len(words)} words written to {output_path}")

    if args.emit_flat is not None:
        flat_path = Path(args.emit_flat) if isinstance(args.emit_flat, str) else source_path.with_suffix(".flat")
        with open(flat_path, "w") as f:
            for line_no, text in instructions:
                f.write(f"{text}  # line {line_no}\n")
        print(f"[+] {len(instructions)} flattened instruction(s) written to {flat_path}")

    if args.emit_params is not None:
        header_path = Path(args.emit_params) if isinstance(args.emit_params, str) else source_path.with_suffix(".h")
        written = write_if_changed(header_path, c_header(source_path, params, words))
        report(header_path, written, f"{len(words)} word(s) and {len(params)} param offset(s)")

    if args.emit_svh is not None:
        svh_path = Path(args.emit_svh) if isinstance(args.emit_svh, str) else source_path.with_suffix(".svh")
        written = write_if_changed(svh_path, sv_header(source_path, params, words))
        report(svh_path, written, f"{len(words)} word(s) and {len(params)} param offset(s)")


if __name__ == "__main__":
    main()
