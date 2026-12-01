PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
SKILLS_DIR ?= $(HOME)/.claude/skills

.PHONY: build test install uninstall preview clean

build:
	swift build -c release

test:
	swift test

install: build
	install -d "$(BINDIR)"
	-@"$(BINDIR)/feuz" quit >/dev/null 2>&1
	install -m 755 .build/release/feuz "$(BINDIR)/feuz"
	"$(BINDIR)/feuz" skill install --dir "$(SKILLS_DIR)"
	@case ":$$PATH:" in *":$(BINDIR):"*) ;; *) echo "note: add $(BINDIR) to your PATH" ;; esac

uninstall:
	-@"$(BINDIR)/feuz" quit >/dev/null 2>&1
	rm -f "$(BINDIR)/feuz"
	rm -rf "$(SKILLS_DIR)/feuz"

preview: build
	.build/release/feuz _render feuz-preview.png

clean:
	rm -rf .build
