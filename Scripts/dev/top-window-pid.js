// osascript -l JavaScript Scripts/dev/top-window-pid.js X Y
// Prints the process id that owns the frontmost on-screen window at screen point (X, Y)
// (top-left origin, points), or "none". Scripts/dev/selftest.sh captures a scene only when
// that is the app under test: otherwise the picture would show whatever the author has in
// front (another app, a full-screen space, their own carTerm).
ObjC.import('CoreGraphics');
function run(argv) {
  var x = Number(argv[0]), y = Number(argv[1]);
  var list = ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements, 0));
  for (var i = 0; i < list.count; i++) {
    var w = list.objectAtIndex(i), b = w.objectForKey('kCGWindowBounds');
    var bx = b.objectForKey('X').js, by = b.objectForKey('Y').js, bw = b.objectForKey('Width').js, bh = b.objectForKey('Height').js;
    if (w.objectForKey('kCGWindowAlpha').js > 0 && bw > 50 && bh > 50 && x >= bx && x < bx + bw && y >= by && y < by + bh) {
      return String(w.objectForKey('kCGWindowOwnerPID').js);
    }
  }
  return 'none';
}
