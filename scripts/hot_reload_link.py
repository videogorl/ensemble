"""Expose existing Swift default-argument functions in the opt-in simulator link."""

from pathlib import Path
import re
import shlex
import struct


# Mach-O 64-bit little-endian object files and their nlist_64 symbol entries.
MH_MAGIC_64 = 0xFEEDFACF
MH_OBJECT = 1
LC_SYMTAB = 2
N_STAB = 0xE0
N_TYPE = 0x0E
N_SECT = 0x0E
N_PEXT = 0x10
N_EXT = 0x01
HEADER = struct.Struct("<8I")
LOAD_COMMAND = struct.Struct("<2I")
SYMTAB = struct.Struct("<6I")
SYMBOL = struct.Struct("<IBBHQ")
DEFAULT_ARGUMENT = re.compile(rb"_\$s.*fA\d*_")


def export_default_arguments(source, destination):
    data = bytearray(source.read_bytes())
    magic, _, _, file_type, command_count, *_ = HEADER.unpack_from(data)
    if magic != MH_MAGIC_64 or file_type != MH_OBJECT:
        raise ValueError(f"Expected a 64-bit Mach-O object in the simulator link: {source}")
    offset = HEADER.size
    for _ in range(command_count):
        command, size = LOAD_COMMAND.unpack_from(data, offset)
        if command == LC_SYMTAB:
            _, _, symbols, count, strings, length = SYMTAB.unpack_from(data, offset)
            break
        offset += size
    else:
        return 0

    exported = 0
    for offset in range(symbols, symbols + count * SYMBOL.size, SYMBOL.size):
        name, kind, *_ = SYMBOL.unpack_from(data, offset)
        if kind & N_STAB or kind & N_TYPE != N_SECT or not kind & N_PEXT:
            continue
        start = strings + name
        end = data.find(0, start, strings + length)
        if end >= 0 and DEFAULT_ARGUMENT.fullmatch(data, start, end):
            # Swift keeps default-argument functions private even in an interposable build.
            data[offset + 4] = (kind | N_EXT) & ~N_PEXT
            exported += 1
    if exported:
        destination.write_bytes(data)
    return exported


def relink_command(build_log, binary, directory):
    with build_log.open(errors="replace") as log:
        for line in log:
            if "/clang " not in line or " -o " not in line or "/Ensemble.app/Ensemble.debug.dylib" not in line:
                continue
            argv = shlex.split(line)
            output = argv.index("-o") + 1
            if Path(argv[output]).resolve() == binary:
                break
        else:
            raise ValueError("The simulator build log is missing the Ensemble.debug.dylib link command.")

    directory.mkdir()
    filelist_argument = argv.index("-filelist") + 1
    source_objects = Path(argv[filelist_argument]).read_text().splitlines()
    linked_objects = []
    exported = 0
    for index, path in enumerate(map(Path, source_objects)):
        copy = directory / f"{index}-{path.name}"
        count = export_default_arguments(path, copy)
        linked_objects.append(str(copy if count else path))
        exported += count

    filelist = directory / "Ensemble.LinkFileList"
    filelist.write_text("\n".join(linked_objects) + "\n")
    argv[filelist_argument] = str(filelist)
    argv[output] = str(directory / binary.name)
    for flag in ("-object_path_lto", "-dependency_info"):
        if flag in argv:
            argument = argv.index(flag) + 1
            if argv[argument] == "-Xlinker":
                argument += 1
            argv[argument] = str(directory / Path(argv[argument]).name)
    return argv, exported
