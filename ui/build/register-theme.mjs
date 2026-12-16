// Registers a theme folder under src/themes/<name> with a dspace-angular checkout, the three
// places upstream lists themes by hand: the style bundle in angular.json, and the eager and
// listable component lists. Run from the checkout's root: node register-theme.mjs nmbgmr
import { readFileSync, writeFileSync } from 'node:fs';

const name = process.argv[2];
if (!/^[a-z][a-z0-9-]*$/.test(name ?? '')) {
  console.error('usage: node register-theme.mjs <theme-name>');
  process.exit(1);
}
const ident = name.toUpperCase().replace(/-/g, '_');

// angular.json: one non-injected style bundle per theme, in every build configuration that
// lists the dspace theme's bundle (browser build and tests).
const angular = JSON.parse(readFileSync('angular.json', 'utf8'));
let bundles = 0;
(function walk(node) {
  if (Array.isArray(node)) {
    const i = node.findIndex((s) => s && s.bundleName === 'dspace-theme');
    if (i >= 0 && !node.some((s) => s && s.bundleName === `${name}-theme`)) {
      node.splice(i + 1, 0, { input: `src/themes/${name}/styles/theme.scss`, inject: false, bundleName: `${name}-theme` });
      bundles++;
    }
    node.forEach(walk);
  } else if (node && typeof node === 'object') {
    Object.values(node).forEach(walk);
  }
})(angular);
if (bundles === 0) throw new Error('angular.json: no dspace-theme style bundle found');
writeFileSync('angular.json', JSON.stringify(angular, null, 2) + '\n');

function addToList(file, exportName, importName, listName) {
  let src = readFileSync(file, 'utf8');
  if (src.includes(`./${name}/`)) return;
  const anchor = `export const ${listName} = [`;
  if (!src.includes(anchor)) throw new Error(`${file}: "${anchor}" not found`);
  src = `import { ${exportName} as ${importName} } from './${name}/${file.includes('listable') ? 'lazy-listable-components' : 'eager-theme-components'}';\n` + src;
  src = src.replace(anchor, `${anchor}\n  ...${importName},`);
  writeFileSync(file, src);
}
addToList('src/themes/eager-themes-components.ts', 'COMPONENTS', `${ident}_THEME_EAGER_COMPONENTS`, 'EAGER_THEME_COMPONENTS');
addToList('src/themes/themes-listable-components.ts', 'LISTABLE_COMPONENTS', `${ident}_LISTABLE_COMPONENTS`, 'THEME_LISTABLE_COMPONENTS');
console.log(`registered theme ${name} (${bundles} style bundle(s))`);
