"""Build a Windows viewer, automated qualification harness or development candidate."""
from pathlib import Path
import argparse, json, re, shutil, subprocess, sys, tempfile
from godot_toolchain import RELEASE, WINDOWS_TEMPLATE_SHA256, verify_project
from package_integrity import RECEIPT, inventory, sha256, verify

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--godot', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--engine', type=Path, help='Optional official Windows engine executable to copy as GSViewer.exe.')
parser.add_argument('--engine-kind', choices=('ordinary', 'release-template'), default='ordinary')
parser.add_argument('--production', action='store_true', help='Use the pinned optimized engine and omit tests and unused media.')
parser.add_argument('--qualification', action='store_true', help='Export the dedicated release-check scene instead of the application entry point.')
parser.add_argument('--include-cortex', action='store_true', help='Verify and copy the external portable Cortex models and CPU runtimes beside the executable.')
parser.add_argument('--user-data-name', default=None, help='Separate app-data identity for an isolated qualification package.')
args = parser.parse_args()
subprocess.run([sys.executable,str(ROOT / 'tools/generate_credits.py'),'--check'],check=True)
if args.production:
    verify_project(ROOT)
    if args.qualification or not args.engine or args.engine_kind != 'release-template':
        parser.error('Production requires the real main scene and an optimized Windows template.')
    if sha256(args.engine) != WINDOWS_TEMPLATE_SHA256:
        parser.error('Unexpected Windows release template for the pinned engine.')
    version = subprocess.check_output([str(args.godot), '--version'], text=True).strip()
    if not version.startswith(RELEASE + '.stable.'):
        parser.error('The editor must match the pinned stable template.')
if not args.user_data_name and not args.production:
    args.user_data_name = 'GS Packaged Qualification'
if args.user_data_name and not re.fullmatch(r'[A-Za-z0-9 _-]{1,80}', args.user_data_name):
    parser.error('--user-data-name must be a simple app-data directory name.')
native_descriptor = ROOT / 'rust/spatial_ml/spatial_ml.gdextension'
if (ROOT / 'rust/spatial_ml/bin/windows').exists() and not native_descriptor.is_file():
    raise SystemExit('Native binaries exist without their generated GDExtension descriptor. Run tools/setup_native_ml.py before packaging.')
output = args.output.resolve()
if output == ROOT or ROOT.is_relative_to(output):
    raise SystemExit('Choose a dedicated package directory.')
if (args.production or args.include_cortex) and output.exists():
    raise SystemExit('Choose a new output directory for a production or portable package.')
output.mkdir(parents=True, exist_ok=True)
log_path = output.with_name(output.name + '-export.log') if args.production else output / 'export.log'
work = Path(tempfile.mkdtemp(prefix='gs-package-source-'))
for directory in ('modules', 'addons', 'assets', 'tests', 'rust/spatial_ml/models', 'rust/spatial_ml/bin'):
    if args.production and directory == 'tests':
        continue
    source = ROOT / directory
    if source.exists():
        # The app does not reference this legacy editor add-on. Its global
        # VirtualJoystick class collides with Godot 4.7's native class even
        # when an export filter excludes its files (the class cache retains it).
        omitted = ['virtual_joystick'] if directory == 'addons' else []
        if args.production and directory == 'assets':
            omitted.extend(['video', 'icons', 'images'])
        if args.production and directory == 'rust/spatial_ml/bin':
            omitted.append('build-receipt.json')
        shutil.copytree(source, work / directory, ignore=shutil.ignore_patterns('~*', '*.TMP', '__pycache__', *omitted))
for name in ('main.tscn', 'icon.svg', 'export_presets.cfg', 'rust/spatial_ml/spatial_ml.gdextension'):
    source = ROOT / name
    if source.exists():
        (work / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, work / name)
project = (ROOT / 'project.godot').read_text(encoding='utf-8')
if args.user_data_name:
    project = re.sub(r'config/name="[^"]*"', 'config/name="' + args.user_data_name + '"', project)
else:
    args.user_data_name = re.search(r'^config/name="([^"]+)"', project, re.M)[1]
entry = 'res://tests/release_checks.tscn' if args.qualification else 'res://main.tscn'
project = re.sub(r'run/main_scene=.*', 'run/main_scene="' + entry + '"', project)
project = re.sub(r'ImGuiRoot=.*', 'ImGuiRoot="*res://addons/imgui-godot/data/ImGuiRoot.tscn"', project)
(work / 'project.godot').write_text(project, encoding='utf-8')
startup = None
if __import__('os').name == 'nt':
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
logs = []
for command in (['--headless', '--editor', '--import', '--single-threaded-scene'],
                ['--headless', '--editor', '--export-pack', 'Windows Desktop', str(output / 'GSViewer.pck')]):
    result = subprocess.run([str(args.godot), '--path', str(work), *command], capture_output=True,
                            text=True, encoding='utf-8', errors='replace', startupinfo=startup, timeout=180)
    log = result.stdout + result.stderr
    logs.append(log)
    fatal_errors = [line for line in log.splitlines() if 'ERROR:' in line
                    or 'ObjectDB instances leaked at exit' in line]
    if result.returncode or fatal_errors:
        log_path.write_text('\n'.join(logs), encoding='utf-8')
        raise SystemExit('Godot package creation failed; inspect export.log.')
log_path.write_text('\n'.join(logs), encoding='utf-8')
plain_export = re.sub(r'\x1b\[[0-9;]*m', '', logs[-1])
stored = sorted(set(re.findall(r'Storing File: res://([^\r\n]+)', plain_export)))
if args.production:
    if not {'main.tscn.remap', 'assets/legal/credits.json', 'assets/legal/notices.txt'} <= set(stored):
        raise SystemExit('Missing production entry point, credits or notices.')
    forbidden = [p for p in stored if p.startswith(('tests/', 'assets/video/', 'assets/icons/', 'assets/images/'))
                 or p.endswith(('.ply', '.gsres', 'build-receipt.json'))]
    if forbidden:
        raise SystemExit('Unexpected production content: ' + ', '.join(forbidden[:4]))
# --export-pack does not copy the libraries referenced by GDExtension descriptors.
for descriptor in work.rglob('*.gdextension'):
    pattern = r'^windows\.release\.[^=]+?=\s*"([^"]+)"' if args.production else r'^windows\.[^=]+?=\s*"([^"]+)"'
    for value in re.findall(pattern, descriptor.read_text(), re.M):
        source = work / value.removeprefix('res://') if value.startswith('res://') else descriptor.parent / value
        if not source.is_file():
            raise SystemExit('Missing Windows extension library: ' + str(source))
        destination = output / source.relative_to(work)
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)
for folder in ('addons', 'assets', 'rust/spatial_ml/models', 'rust/spatial_ml/bin/windows/runtime', 'modules/spatial_intelligence/models'):
    for source in (ROOT / folder).rglob('*'):
        if source.is_file() and any(word in source.name.lower() for word in ('license', 'licence', 'notices', 'copyright', 'attribution', 'ofl.')):
            destination = output / 'licenses' / source.relative_to(ROOT)
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)
if (ROOT / 'LICENSE').exists():
    shutil.copy2(ROOT / 'LICENSE', output / 'LICENSE')
for name in ('CREDITS.md','THIRD_PARTY_NOTICES.txt'):
    shutil.copy2(ROOT / name,output / name)
if (ROOT / 'docs/provenance/rust-licenses').exists():
    shutil.copytree(ROOT / 'docs/provenance/rust-licenses', output / 'licenses/rust', dirs_exist_ok=True)
if (ROOT / 'docs/provenance/Godot-LICENSE.txt').exists():
    shutil.copy2(ROOT / 'docs/provenance/Godot-LICENSE.txt', output / 'licenses/Godot-LICENSE.txt')
if args.engine:
    shutil.copy2(args.engine.resolve(), output / 'GSViewer.exe')
if args.include_cortex:
    subprocess.run(['powershell.exe', '-NoProfile', '-File', str(ROOT / 'tools/verify_cortex_bundle.ps1'),
                    '-Destination', str(output / 'resources/cortex')], check=True)
receipt = {'type': 'unsigned optimized-template candidate' if args.engine_kind == 'release-template' else 'unsigned development candidate', 'source_free': True,
           'engine_kind': args.engine_kind,
           'production': args.production, 'packed_resources': stored if args.production else [],
           'user_data_name': args.user_data_name,
           'entry_point': entry,
           'engine_sha256': sha256(args.engine) if args.engine else None,
           'portable_cortex': args.include_cortex,
           'known_export_warnings': [line for log in logs for line in log.splitlines() if 'ERROR:' in line or 'WARNING:' in line],
           'files': inventory(output, args.production)}
if args.production and receipt['known_export_warnings']:
    raise SystemExit('Unexpected export warnings. Inspect the separate export log.')
(output / RECEIPT).write_text(json.dumps(receipt, indent=2) + '\n', encoding='utf-8')
if args.engine:
    verify(output)
print('Unsigned package:', output)
print('Receipt SHA-256:', sha256(output / RECEIPT))
print('Export warning lines:', len(receipt['known_export_warnings']))
print('Isolated export source retained for diagnostics:', work)
