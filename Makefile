PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
APPDIR ?= $(HOME)/Applications
SKILLS_DIR ?= $(HOME)/.claude/skills

BUNDLE = .build/Feuz.app

.PHONY: build test app install uninstall preview demo clean

build:
	swift build -c release

test:
	swift test

# Feuz.app wraps the same binary as the CLI; launched as an app it runs the menu bar item and overlay.
app: build
	rm -rf $(BUNDLE) .build/AppIcon.iconset
	.build/release/feuz _icon .build/AppIcon.iconset >/dev/null
	mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources
	iconutil -c icns .build/AppIcon.iconset -o $(BUNDLE)/Contents/Resources/AppIcon.icns
	cp App/Info.plist $(BUNDLE)/Contents/Info.plist
	cp .build/release/feuz $(BUNDLE)/Contents/MacOS/feuz
	codesign --force --sign - $(BUNDLE)

# Installs Feuz.app, links the CLI to the binary inside it, installs the agent skill, and opens the app.
install: app
	-@"$(BINDIR)/feuz" quit >/dev/null 2>&1
	mkdir -p "$(APPDIR)" "$(BINDIR)"
	rm -rf "$(APPDIR)/Feuz.app"
	cp -R $(BUNDLE) "$(APPDIR)/Feuz.app"
	ln -sf "$(APPDIR)/Feuz.app/Contents/MacOS/feuz" "$(BINDIR)/feuz"
	"$(BINDIR)/feuz" skill install --dir "$(SKILLS_DIR)"
	open "$(APPDIR)/Feuz.app"
	@case ":$$PATH:" in *":$(BINDIR):"*) ;; *) echo "note: add $(BINDIR) to your PATH" ;; esac

uninstall:
	-@"$(BINDIR)/feuz" quit >/dev/null 2>&1
	rm -f "$(BINDIR)/feuz"
	rm -rf "$(APPDIR)/Feuz.app" "$(SKILLS_DIR)/feuz"

preview: build
	.build/release/feuz _render feuz-preview.png bars
	.build/release/feuz _render feuz-burn.png burn
	.build/release/feuz _render feuz-icon.png icon
	.build/release/feuz _render feuz-panel.png panel
	.build/release/feuz _render feuz-history.png history

# Renders the README's demo offscreen, frame by frame, and encodes it with ffmpeg.
demo: build
	rm -rf .build/demo
	.build/release/feuz _render .build/demo demo
	mkdir -p docs
	ffmpeg -loglevel error -y -framerate 20 -i .build/demo/%04d.png \
		-vf "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
		-loop 0 docs/demo.gif

clean:
	rm -rf .build
