## Requirements

- [`gentoolkit`](https://wiki.gentoo.org/wiki/Gentoolkit) for `revdep-rebuild`, `eclean-dist`, and `eclean-pkg` (recommended)
- [`genkernel`](https://wiki.gentoo.org/wiki/Genkernel) if you want automatic kernel + initramfs builds (optional)

## Installation

```bash
git clone https://github.com/A45A45/gentooupdate.sh
cd gentooupdate.sh
chmod +x gentooupdate.sh
```

### Options

| Option | Description |
|---|---|
| `--kernel` | Build and install the kernel if new sources are available |
| `--kernel-only` | Skip the system update, only run the kernel build step |
| `--no-bootloader` | Skip regenerating the GRUB config after a kernel build |
| `--no-clean` | Skip `depclean`, `eclean-dist`, and `eclean-pkg` |
| `--pretend` | Dry run — passes `--pretend` to emerge, no changes made |
| `--quiet` | Suppress output to terminal, log to file only (good for cron) |
