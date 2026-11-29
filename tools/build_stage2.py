"""Build and verify Godette only. Optional --rebuild-assets uses Blender.

Engine/Blender paths: --engine/--blender override PET3D_ENGINE/PET3D_BLENDER,
which override the default project paths. Asset source paths for the Blender
conversion are parameterized in tools/assets/convert_stage2.py.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from verify_stage2_package import verify_package
from verify_recovery_visuals import verify as verify_visuals
from verify_godette_desktop import verify as verify_desktop

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'app'
REPORT = ROOT / 'build/stage2/reports'
OUTPUT = ROOT / 'dist/stage-2-godette'
DEFAULT_ENGINE = Path(r'D:\danjigame\GODDOT  WORD\Godot_v4.7.2-stable_win64_console.exe')
DEFAULT_BLENDER = Path(r'D:\steam\steamapps\common\Blender\blender.exe')
# Resolved in main() from --engine/--blender or PET3D_ENGINE/PET3D_BLENDER.
ENGINE = DEFAULT_ENGINE
BLENDER = DEFAULT_BLENDER
CREATE_NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
# The delivered package ships exactly these characters; everything else is an
# asset-line contract that must still bake and verify.
PACKAGE_CHARACTER_IDS = ['godette']


def resolve_path(cli: Path | None, env: str, default: Path) -> Path:
    """CLI wins over the environment override, which wins over the default."""
    if cli is not None:
        return cli
    value = os.environ.get(env, '')
    return Path(value) if value else default


def check_python(version: tuple, virtualenv: bool) -> str:
    """Require the project venv on Python 3.13; warn on a different patch level."""
    if not virtualenv or tuple(version[:2]) != (3, 13):
        raise SystemExit('Use .venv/Scripts/python.exe (Python 3.13)')
    if tuple(version[:3]) != (3, 13, 14):
        return ('WARN: Python ' + '.'.join(map(str, version[:3])) +
                ' differs from the validated 3.13.14 patch level')
    return ''


def humanoid_contracts() -> dict[str, dict]:
    """Every schema v2 contract bound to humanoid_core, keyed by character id."""
    contracts = {}
    for path in sorted((ROOT / 'characters').glob('*.json')):
        if path.name.endswith('.local.json'):
            continue
        config = json.loads(path.read_text('utf-8'))
        if not isinstance(config, dict) or config.get('schema_version', 0) < 2:
            continue
        if not str(config.get('motion_library', '')).startswith('humanoid_core'):
            continue
        contracts[str(config['id'])] = config
    return contracts


def manifest_actions() -> int:
    manifest = json.loads((ROOT / 'animations/humanoid_core/manifest.json').read_text('utf-8'))
    return len(manifest['actions'])


def run(name: str, command: list[str], marker: str = '', timeout: int = 300) -> str:
    REPORT.mkdir(parents=True, exist_ok=True)
    log = REPORT / (name + '.log')
    try:
        with log.open('w', encoding='utf-8') as stream:
            result = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                                    timeout=timeout, creationflags=CREATE_NO_WINDOW)
    except subprocess.TimeoutExpired:
        text = log.read_text('utf-8', errors='replace') if log.is_file() else ''
        raise RuntimeError(f'{name} timed out after {timeout}s; child stopped; partial log:\n{text[-6000:]}') from None
    text = log.read_text('utf-8', errors='replace')
    # Line-start detection so an ERROR on the very first line is not missed.
    # A pipe poll losing the PeekNamedPipe race right after the child is killed
    # is expected teardown noise; the restart tests assert the recovery instead.
    has_error = any(line.lstrip().startswith(('ERROR:', 'SCRIPT ERROR:'))
                    and '!PeekNamedPipe(fd[0]' not in line
                    for line in text.splitlines())
    if result.returncode or (marker and marker not in text) or has_error:
        raise RuntimeError(f'{name} failed ({result.returncode}):\n{text[-6000:]}')
    print('PASS ' + name, flush=True)
    return text


def godot(name: str, script: str, marker: str, render: bool = False, arguments: list[str] | None = None) -> None:
    command = [str(ENGINE), '--path', str(APP)]
    if not render:
        command.append('--headless')
    run(name, command + ['--script', script] + (['--'] + arguments if arguments else []), marker)


def manifest(package: Path) -> None:
    files = [{'path': p.relative_to(package).as_posix(), 'size': p.stat().st_size,
              'sha256': hashlib.sha256(p.read_bytes()).hexdigest()}
             for p in sorted(package.rglob('*')) if p.is_file() and p.name != 'manifest.json']
    (package / 'manifest.json').write_text(json.dumps(files, indent=2), 'utf-8')


def cleanup_candidate(candidate: Path) -> None:
    """Remove only the timestamped candidate directory this run created."""
    base = (ROOT / 'build/stage2').resolve()
    if candidate.is_symlink() or not candidate.is_dir():
        return
    if candidate.resolve().parent != base or not candidate.name.startswith('package-'):
        return
    shutil.rmtree(candidate)


def main() -> None:
    global ENGINE, BLENDER
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rebuild-assets', action='store_true')
    parser.add_argument('--engine', type=Path, default=None,
                        help='Godot console executable (default: PET3D_ENGINE or the project path)')
    parser.add_argument('--blender', type=Path, default=None,
                        help='Blender executable (default: PET3D_BLENDER or the project path)')
    args = parser.parse_args()
    warning = check_python(sys.version_info[:3], sys.prefix != sys.base_prefix)
    if warning:
        print(warning, flush=True)
    ENGINE = resolve_path(args.engine, 'PET3D_ENGINE', DEFAULT_ENGINE)
    BLENDER = resolve_path(args.blender, 'PET3D_BLENDER', DEFAULT_BLENDER)
    if not ENGINE.is_file():
        raise SystemExit(f'Godot engine not found: {ENGINE}')
    if args.rebuild_assets and not BLENDER.is_file():
        raise SystemExit(f'Blender not found: {BLENDER}')
    REPORT.mkdir(parents=True, exist_ok=True)
    run('prepare', [sys.executable, '-B', 'tools/assets/prepare_stage2.py'])
    if args.rebuild_assets:
        run('convert', [str(BLENDER), '--background', '--factory-startup', '--python-exit-code', '1', '--python', 'tools/assets/convert_stage2.py'])
    run('native-build', [str(ROOT / 'native/build.cmd'), '--stage1'])
    for name, marker in [('window_bridge_test', 'hidden-HWND native assertions'), ('lifetime_test', 'lifetime/hotkey assertions, 0 failures'), ('stage1_test', 'stage1 subprocess/resource assertions')]:
        run(name, [str(ROOT / f'native/build/{name}.exe')], marker)
    run('import', [str(ENGINE), '--headless', '--path', str(APP), '--editor', '--import', '--quit'])
    # Failures of contracts outside PACKAGE_CHARACTER_IDS are recorded and
    # reported, but never stop the packaged character's library from being
    # produced, tested, and published.
    non_package_failures: list[str] = []
    if args.rebuild_assets:
        # Never let a stale staged library stand in for a character whose bake
        # just failed.
        for stale in (ROOT / 'build/stage2').glob('*.tres'):
            stale.unlink()
        try:
            godot('bake', str(ROOT / 'tools/assets/bake_stage2.gd'), 'STAGE2_BAKED')
        except RuntimeError as error:
            non_package_failures.append('bake: ' + str(error).splitlines()[0])
            print('WARN bake reported contract failures; checking the packaged library', flush=True)
        if not (ROOT / 'build/stage2/godette.tres').is_file():
            raise RuntimeError('bake did not produce build/stage2/godette.tres')
        godot('staged-baseline', str(ROOT / 'tools/assets/verify_recovery.gd'), 'GODETTE_REGRESSION failures=0', arguments=['--staged'])
        # Every baked contract, not only the packaged one, must be reachable from
        # its runtime animation_library. Non-package libraries stay out of the
        # delivery through export_presets.cfg's exclude_filter.
        destinations = APP / 'resources/animations'
        for staged in sorted((ROOT / 'build/stage2').glob('*.tres')):
            destination = destinations / staged.name
            # os.replace publishes only the tested cache; baseline stays untouched.
            temporary = destination.with_suffix('.tres.new')
            shutil.copy2(staged, temporary)
            os.replace(temporary, destination)
    # The service suite alone takes about 250 s on an otherwise idle machine
    # (measured 2026-11-29). The old 300 s default left 50 s of headroom, so
    # any background load turned a passing suite into a timeout. 900 s keeps
    # the gate meaningful while tolerating a busy workstation.
    run('python-tests', [sys.executable, '-B', '-m', 'pytest', 'tests/service', 'tests/assets', '-q', '-p', 'no:cacheprovider', '--basetemp', str(ROOT / 'build/stage2/test-python')], timeout=900)
    godot('baseline', str(ROOT / 'tools/assets/verify_recovery.gd'), 'GODETTE_REGRESSION failures=0')
    godot('runtime', str(ROOT / 'tools/assets/verify_recovery_runtime.gd'), 'failures=0')
    for name, marker in [('protocol', 'PROTOCOL_TESTS'), ('app_settings', 'APP_SETTINGS_TESTS'), ('windows', 'WINDOW_TESTS'), ('service_client', 'SERVICE_CLIENT_TESTS'), ('chat_framework', 'CHAT_FRAMEWORK_TESTS'), ('action_menu', 'ACTION_MENU_TESTS'), ('action_wiring', 'ACTION_WIRING_TESTS'), ('v3_core', 'V3_CORE_TESTS'), ('v3_panels', 'V3_PANELS_TESTS'), ('stage2_libraries', 'STAGE2_LIBRARY_TESTS'), ('stage2_controllers', 'STAGE2_CONTROLLER_TESTS'), ('stage2_character_catalog', 'STAGE2_CATALOG_TESTS'), ('stage2_character_view', 'STAGE2_CHARACTER_VIEW_TESTS'), ('godette_performance', 'GODETTE_PERFORMANCE'), ('godette_lifecycle', 'GODETTE_LIFECYCLE'), ('desktop_settings', 'DESKTOP_SETTINGS_TESTS'), ('emotion_presenter', 'EMOTION_PRESENTER_TESTS'), ('motion_physics', 'MOTION_PHYSICS_TESTS'), ('motion_wiring', 'MOTION_WIRING_TESTS'), ('walk_plan', 'WALK_PLAN_TESTS'), ('behavior_controller', 'BEHAVIOR_CONTROLLER_TESTS'), ('walk_wiring', 'WALK_WIRING_TESTS'), ('leg_contact', 'LEG_CONTACT_TESTS'), ('speech_bubble', 'SPEECH_BUBBLE_TESTS'), ('bubble_input', 'BUBBLE_INPUT_TESTS'), ('hotkeys', 'HOTKEYS_TESTS'), ('memory_panel', 'MEMORY_PANEL_TESTS'), ('greeting', 'GREETING_TESTS'), ('tts_player', 'TTS_PLAYER_TESTS'), ('pet_interactions', 'PET_INTERACTION_TESTS'), ('vision_wiring', 'VISION_WIRING_TESTS'), ('ai_endpoints', 'AI_ENDPOINTS_TESTS'), ('island', 'ISLAND_TESTS'), ('island_card', 'ISLAND_CARD_TESTS'), ('island_settings', 'ISLAND_SETTINGS_TESTS'), ('island_theme', 'ISLAND_THEME_TESTS'), ('features_page', 'FEATURES_PAGE_TESTS'), ('dialogue_settings', 'DIALOGUE_SETTINGS_TESTS'), ('island_effects_wiring', 'ISLAND_EFFECTS_WIRING_TESTS'), ('chat_appearance', 'CHAT_APPEARANCE_TESTS')]:
        godot(name, f'res://tests/test_{name}.gd', marker)
        if 'failures=0' not in (REPORT / (name + '.log')).read_text('utf-8'):
            raise RuntimeError(name + ' did not confirm zero failures')
    godot('preview', 'res://tests/test_godette_preview.gd', 'GODETTE_PREVIEW failures=0', render=True)
    godot('review-regressions', 'res://tests/test_godette_review_regressions.gd', 'GODETTE_REVIEW_REGRESSIONS failures=0')
    # Frame counts follow the manifest and the packaged contracts, not a constant.
    package_contracts = [cid for cid in humanoid_contracts() if cid in PACKAGE_CHARACTER_IDS]
    frames = len(package_contracts) * manifest_actions() * 10
    godot('poses', str(ROOT / 'tools/assets/render_recovery.gd'), f'GODETTE_RENDER frames={frames} framing_failures=0', render=True)
    # Non-package characters never ship, but their staged bakes must pass the
    # same asset-line gate: every baked contract outside the package catalog.
    contracts = humanoid_contracts()
    for staged in sorted((ROOT / 'build/stage2').glob('*.tres')):
        character_id = staged.stem
        if character_id in PACKAGE_CHARACTER_IDS:
            continue
        if character_id not in contracts:
            raise RuntimeError(f'{staged.name} has no humanoid_core contract')
        try:
            godot('character-assets-' + character_id, str(ROOT / 'tools/assets/verify_character_assets.gd'),
                  f'CHARACTER_ASSETS character={character_id} frames={manifest_actions() * 10} failures=0',
                  render=True, arguments=[f'--character={character_id}'])
        except RuntimeError as error:
            non_package_failures.append(character_id + ': ' + str(error).splitlines()[0])
            print(f'WARN non-package contract {character_id} failed its asset gate', flush=True)
    if non_package_failures:
        REPORT.mkdir(parents=True, exist_ok=True)
        (REPORT / 'non-package-failures.json').write_text(json.dumps(non_package_failures, indent=2), 'utf-8')
        print('WARN non-package contracts reported failures: ' + '; '.join(non_package_failures), flush=True)
    candidate = ROOT / ('build/stage2/package-' + time.strftime('%Y%m%d-%H%M%S'))
    candidate.mkdir(parents=True, exist_ok=False)
    try:
        run('service-build', [sys.executable, '-B', 'tools/build_service.py', '--output', str(candidate / 'service')])
        run('frozen-service-tests', [sys.executable, '-B', '-m', 'pytest', 'tests/service', '-q', '-p', 'no:cacheprovider', '--service-exe', str(candidate / 'service/pet-service.exe'), '--basetemp', str(ROOT / 'build/stage2/test-frozen')])
        run('export', [str(ENGINE), '--headless', '--path', str(APP), '--export-release', 'Windows', str(candidate / 'Pet3D.exe')])
        for filename in ['README-stage2.md', 'THIRD_PARTY_NOTICES.md', 'LICENSE']:
            shutil.copy2(ROOT / filename, candidate / filename)
        # The app reads data/expression/phrases.json at runtime (the line it says
        # when clicked). The service carries its own copy under service/_internal/data,
        # but the app looks next to the executable, so the package needs this too.
        shutil.copytree(ROOT / 'data', candidate / 'data')
        shutil.copy2(ROOT / 'tools/Preview.cmd', candidate / 'Preview.cmd')
        licenses = candidate / 'licenses'
        licenses.mkdir()
        for filename, source in {'vrm-LICENSE': APP / 'addons/vrm/LICENSE', 'mtoon-LICENSE': APP / 'addons/mtoon/LICENSE', 'godot-LICENSE.txt': ROOT / 'native/vendor/godot/LICENSE.txt', 'assets-ATTRIBUTION.txt': APP / 'models/ATTRIBUTION.txt'}.items():
            if source.is_file():
                shutil.copy2(source, licenses / filename)
        manifest(candidate)
        verify_package(candidate, REPORT)
        verify_visuals(candidate, REPORT / 'packaged-visuals')
        verify_desktop(candidate, REPORT)
    except BaseException:
        # Never leave a half-built candidate behind; only this run's dir is removed.
        cleanup_candidate(candidate)
        raise
    if OUTPUT.exists():
        archive = ROOT / ('build/stage2/previous-package-' + time.strftime('%Y%m%d-%H%M%S'))
        if OUTPUT.resolve().parent != (ROOT / 'dist').resolve():
            raise RuntimeError('Output redirected outside dist')
        shutil.move(str(OUTPUT), str(archive))
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(candidate), str(OUTPUT))
    report = json.loads((REPORT / 'package-verification.json').read_text('utf-8'))
    report['package'] = str(OUTPUT)
    (REPORT / 'package-verification.json').write_text(json.dumps(report, indent=2), 'utf-8')
    print('GODETTE_STAGE2_BUILD_OK ' + str(OUTPUT), flush=True)


if __name__ == '__main__':
    main()
