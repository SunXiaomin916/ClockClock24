/** Build on macOS with the system SDK, the existing web assets and no npm dependencies. */
import {execFileSync} from 'node:child_process';
import {copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync} from 'node:fs';
import {dirname, join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import config from '../js/config.js';
import choreography from '../js/choreography.js';

if (process.platform !== 'darwin') throw new Error('The native macOS build needs a Mac and Xcode Command Line Tools.');
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
process.chdir(root);
const {version, productName} = JSON.parse(readFileSync('package.json', 'utf8'));
const tests = process.argv[2] === 'test';
const name = tests ? 'ClockClock24Tests' : productName;
const output = resolve('build', tests ? 'macos-tests' : 'macos-native');
const stage = join(output, 'ClockClock24-macOS');
const app = join(stage, name + '.app');
const contents = join(app, 'Contents');
const resources = join(contents, 'Resources');
const binary = join(contents, 'MacOS', 'ClockClock24');
const run = (program, args, opts = {}) => execFileSync(program, args, {stdio:'inherit', ...opts});
rmSync(output, {recursive:true, force:true});
mkdirSync(dirname(binary), {recursive:true});
mkdirSync(join(resources, 'Scripts'), {recursive:true});
for (const script of ['glyphs.js', 'choreography.js', 'motion.js']) {
  copyFileSync(join('js',script), join(resources,'Scripts',script));
}
// WebKit runs in the build helper only. The wallpaper itself uses native layers.
const artwork = join(resources, 'Artwork');
const exporter = join(output,'make-artwork');
run('xcrun', ['--sdk','macosx','swiftc','tools/macos-artwork.swift','-o',exporter]);
run(exporter, [artwork], {timeout:120000});
const manifest = JSON.parse(readFileSync(join(artwork,'manifest.json'), 'utf8'));
rmSync(join(artwork,'manifest.json'));
for (const file of ['icon.icns','trayTemplate.png']) copyFileSync(join('desktop/assets', file), join(resources, file));

// The inspector and the renderer must offer exactly the same choices.
const catalog = {
  defaults: {...config.DEFAULT, fps:'auto'},
  options: {...config.OPTIONS, fps:['auto', 'eco', ...config.OPTIONS.fps]},
  patterns: choreography.LABELS,
  metals: Object.fromEntries(['silver','gold'].map(name => {
    const {image, frames, columns} = manifest['atlas-'+name];
    return [name, {image, frames:Number(frames), columns:Number(columns)}];
  })),
  themes: config.OPTIONS.theme.map(id => {
    const {bg, halo, panel, panelHi, hole, hand, hand2, bright, metals} = config.THEMES[id];
    const assets = manifest[id];
    if (!assets?.plate || [0,1].some(i => metals?.[i] ? !assets.shadow : !assets[i])) throw new Error('Incomplete artwork: '+id);
    return {id, name:config.THEME_LABELS[id], bg, halo, panel, panelHi, hole, hand, hand2, bright, metals, assets};
  })
};
writeFileSync(join(resources, 'Catalog.json'), JSON.stringify(catalog));
const info = {
  CFBundleName:name, CFBundleDisplayName:name, CFBundleExecutable:'ClockClock24', CFBundleIconFile:'icon.icns',
  CFBundleIdentifier: tests ? 'local.clockclock24.native.tests' : 'local.clockclock24.native',
  CFBundlePackageType:'APPL', CFBundleInfoDictionaryVersion:'6.0', CFBundleDevelopmentRegion:'zh_CN',
  CFBundleShortVersionString:version, CFBundleVersion:version,
  LSMinimumSystemVersion:'13.0', LSUIElement:true, NSHighResolutionCapable:true, NSPrincipalClass:'NSApplication'
};
const plist = join(contents, 'Info.plist');
writeFileSync(plist, JSON.stringify(info));
run('/usr/bin/plutil', ['-convert','xml1',plist]);
run('/usr/bin/plutil', ['-lint',plist]);

const swift = readdirSync('macos').filter(f => f.endsWith('.swift') && (!tests || f !== 'Launcher.swift'))
  .sort().map(f => join('macos', f));
if (tests) swift.push('tests/macos.swift','tests/macos-rate.swift');
const architectures = tests ? [process.arch === 'arm64' ? 'arm64' : 'x86_64'] : ['arm64', 'x86_64'];
// Some Apple Silicon-only toolchains omit the Intel slice of the optional Swift 5.9
// back-deployment library. This target uses no variadic generics. Verify that below.
const read = (...args) => execFileSync('xcrun', args, {encoding:'utf8'}).trim();
const packs = resolve(dirname(read('--find','swiftc')), '../lib/swift/macosx/libswiftCompatibilityPacks.a');
const slices = architectures.map(arch => {
  const slice = join(output, 'ClockClock24-' + arch);
  console.log('Compiling', name, arch);
  const missingPacks = arch === 'x86_64' && existsSync(packs) && !read('lipo','-archs',packs).includes(arch);
  run('xcrun', ['--sdk','macosx','swiftc','-swift-version','5','-parse-as-library','-target',arch+'-apple-macosx13.0',
    ...(missingPacks ? ['-runtime-compatibility-version','none'] : []),
    '-O','-whole-module-optimization',...swift,'-o',slice]);
  if (missingPacks && /_swift_allocate(Metadata|WitnessTable)Pack/.test(read('nm','-u',slice))) {
    throw new Error('An Intel Swift compatibility library is required. Use a toolchain that includes it.');
  }
  return slice;
});
if (tests) copyFileSync(slices[0], binary);
else run('xcrun', ['lipo','-create', ...slices,'-output',binary]);
for (const arch of architectures) run('xcrun', ['lipo','-verify_arch',arch,binary]);
const identity = !tests && process.env.CC24_SIGN_IDENTITY || '-';
run('/usr/bin/codesign', ['--force','--sign',identity, ...(identity === '-' ? [] : ['--timestamp','--options','runtime']), app]);
run('/usr/bin/codesign', ['--verify','--deep','--strict','--verbose=2',app]);
if (tests) {
  run(binary, ['--autostart', ...(process.argv.includes('--profile') ? ['--profile'] : [])], {timeout:120000});
} else {
  copyFileSync('docs/macOS原生版使用说明.txt',join(stage,'使用说明.txt'));
  if (process.env.CC24_SKIP_ARCHIVES !== '1') {
    mkdirSync('release', {recursive:true});
    run(process.env.CC24_PYTHON || 'python3', ['tools/zip-release.py', stage,
      'release/ClockClock24-' + version + '-macOS-universal.zip']);
  }
  console.log('Built', app);
}
