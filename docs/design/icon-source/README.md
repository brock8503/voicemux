# Icon glyph sources

`chevron.svg` and `wave.svg` are the sources of the app icon's gel glyphs. Icon Composer ignores SVG filters, so
the glyphs ship as PNGs rendered from these in Chrome (which draws the soft inner shadow):

```sh
for n in chevron wave; do
  printf '<html><body style="margin:0;background:transparent">%s</body></html>' "$(cat $n.svg)" > /tmp/$n.html
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
    --force-device-scale-factor=1 --default-background-color=00000000 --window-size=1024,1024 \
    --screenshot=../../../VoiceMuxApp/VoiceMux.icon/Assets/$n.png file:///tmp/$n.html
done
```

See `../icon-exploration.html` for how the design was chosen.
