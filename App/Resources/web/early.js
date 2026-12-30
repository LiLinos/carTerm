// How the page looked last, before anything of it is drawn: Safari colours its bars by the first
// picture and by nothing after it, and nobody wants a dark page to flash up before a light one.
const day = matchMedia('(prefers-color-scheme: light)').matches, bar = document.querySelector('meta[name=theme-color]');
try {
  const all = JSON.parse(localStorage.getItem('looks')), c = (day && all.light) || all, root = document.documentElement.style;
  for (const k in c.ui) root.setProperty('--' + k, c.ui[k]);
  root.colorScheme = c.dark ? 'dark' : 'light';
  bar.content = c.bar;
} catch {
  // The first time: as in the style sheet.
  if (day) bar.content = '#fafaf9';
}
