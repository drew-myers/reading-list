default:
    @just --list

# Build the binary (release mode)
build:
    nim c -d:release -d:ssl -o:rl src/rl.nim

# Build in debug mode (faster compile, better errors)
debug:
    nim c -d:ssl -o:rl src/rl.nim

# Install to /usr/local/bin (requires sudo)
install: build
    sudo cp rl /usr/local/bin/rl
    @echo "✓ Installed rl to /usr/local/bin/rl"

# Uninstall from /usr/local/bin
uninstall:
    sudo rm -f /usr/local/bin/rl
    @echo "✓ Removed rl from /usr/local/bin"

# Run tests
test: build
    nim c -r tests/test_rl.nim

# Remove build artifacts
clean:
    rm -f rl
    @echo "✓ Cleaned"
