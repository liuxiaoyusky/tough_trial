"""Tough Trial local release stages. Run each stage through Workbench execution."""
import argparse
import base64
import contextlib
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
import zipfile

from apple_api import APP_ID, BUNDLE_ID, CONFIG, configuration, private_file, request
from keychain import unlock

BUNDLES = (BUNDLE_ID, BUNDLE_ID + '.LiveActivity')


def validate_profile(profile, team, bundle, certificate):
    expiry = profile['ExpirationDate'].replace(tzinfo=datetime.timezone.utc)
    entitlements = profile['Entitlements']
    if (team not in profile['TeamIdentifier'] or
            expiry <= datetime.datetime.now(datetime.timezone.utc) or
            certificate not in profile['DeveloperCertificates'] or
            entitlements.get('application-identifier') != team + '.' + bundle or
            entitlements.get('get-task-allow') is not False or
            'ProvisionedDevices' in profile or profile.get('ProvisionsAllDevices')):
        raise ValueError('Profile is not the expected valid App Store distribution profile')


def validate_app(info, build, bundle=BUNDLE_ID):
    if info.get('CFBundleIdentifier') != bundle or str(info.get('CFBundleVersion')) != build:
        raise ValueError('Unexpected app bundle or build version')


def run(argv, **kwargs):
    result = subprocess.run(argv, **kwargs)
    if result.returncode:
        # Do not include argv: security commands contain the keychain password.
        raise RuntimeError(f'{Path(argv[0]).name} failed with exit {result.returncode}')
    return result


def json_write(path, value):
    path.write_text(json.dumps(value, indent=2) + '\n')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def profile_content(path):
    return plistlib.loads(run(['/usr/bin/security', 'cms', '-D', '-i', str(path)],
                              capture_output=True).stdout)


def profiles(config):
    certificate = private_file(CONFIG.parent / 'distribution.cer').read_bytes()
    result = {}
    for bundle in BUNDLES:
        path = private_file(config['profiles'][bundle])
        profile = profile_content(path)
        validate_profile(profile, config['team_id'], bundle, certificate)
        result[bundle] = profile
    return result


def install_profiles(ids):
    config = configuration()
    certificate = private_file(CONFIG.parent / 'distribution.cer').read_bytes()
    installed = {}
    for bundle, identifier in zip(BUNDLES, ids):
        response = request('/v1/profiles/' + identifier)['data']['attributes']
        if response['profileState'] != 'ACTIVE':
            raise ValueError('Apple profile is not active')
        path = CONFIG.parent / (identifier + '.mobileprovision')
        path.write_bytes(base64.b64decode(response['profileContent']))
        path.chmod(0o600)
        profile = profile_content(path)
        validate_profile(profile, config['team_id'], bundle, certificate)
        destination = Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles'
        destination.mkdir(parents=True, exist_ok=True)
        target = destination / (profile['UUID'] + '.mobileprovision')
        shutil.copyfile(path, target)
        target.chmod(0o600)
        installed[bundle] = str(path)
        print(json.dumps({'bundle': bundle, 'name': profile['Name'], 'uuid': profile['UUID']}))
    config['profiles'] = installed
    json_write(CONFIG, config)


@contextlib.contextmanager
def signing(config):
    keychain = str(private_file(config['keychain']))
    password = private_file(config['keychain_password_file']).read_text()
    with (CONFIG.parent / 'signing.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            search = run(['/usr/bin/security', 'list-keychains', '-d', 'user'], capture_output=True).stdout.decode()
            if keychain not in search:
                raise ValueError('Dedicated keychain is missing from the user search list')
            unlock(keychain, password)
            yield
        finally:
            run(['/usr/bin/security', 'lock-keychain', keychain], capture_output=True)


def prepare(source, output, build, source_manifest, app_store=False):
    if not build.isdigit() or int(build) <= 0:
        raise ValueError('Build must be a positive integer')
    config = configuration()
    profile_map = profiles(config)
    original = json.loads(source_manifest.read_text())
    for name, expected in original.items():
        if digest(source / name) != expected:
            raise ValueError('Reviewed source changed: ' + name)
    output.mkdir(parents=True, exist_ok=False)
    snapshot = output / 'source'
    # Only the explicit reviewed build inputs; no credentials, data or runtime directories.
    inputs = ['Sources', 'Tests', 'Checks', 'Package.swift', 'Package.resolved',
              'project.yml', 'ToughTrial.xcodeproj', 'LICENSE']
    for name in inputs:
        item = source / name
        if item.is_dir():
            shutil.copytree(item, snapshot / name, ignore=shutil.ignore_patterns('xcuserdata'))
        elif item.is_file():
            snapshot.mkdir(exist_ok=True)
            shutil.copyfile(item, snapshot / name)
    for item in snapshot.rglob('*'):
        if item.is_file() and original.get(str(item.relative_to(snapshot))) != digest(item):
            raise ValueError('Copied input was not in the reviewed manifest: ' + str(item.relative_to(snapshot)))
    project = snapshot / 'ToughTrial.xcodeproj/project.pbxproj'
    data = json.loads(run(['/usr/bin/plutil', '-convert', 'json', '-o', '-', str(project)], capture_output=True).stdout)
    configured = set()
    for value in data['objects'].values():
        settings = value.get('buildSettings', {})
        bundle = settings.get('PRODUCT_BUNDLE_IDENTIFIER')
        if bundle in BUNDLES:
            if app_store:
                conditions = settings.get('SWIFT_ACTIVE_COMPILATION_CONDITIONS', '$(inherited)')
                if isinstance(conditions, list): conditions = ' '.join(conditions)
                settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = conditions + ' TOUGH_TRIAL_APP_STORE'
            settings.update(CODE_SIGN_STYLE='Manual', DEVELOPMENT_TEAM=config['team_id'],
                            CODE_SIGN_IDENTITY=config['signing_identity'],
                            PROVISIONING_PROFILE_SPECIFIER=profile_map[bundle]['UUID'])
            configured.add(bundle)
    if configured != set(BUNDLES):
        raise ValueError('Expected both iOS targets in project')
    project.write_bytes(plistlib.dumps(data))
    manifest = {str(p.relative_to(snapshot)): digest(p) for p in sorted(snapshot.rglob('*')) if p.is_file()}
    json_write(output / 'release.json', {'build': build, 'app_store': app_store, 'reviewed_source': str(source),
               'reviewed_manifest_sha256': digest(source_manifest), 'sources': manifest})


def release_input(output):
    manifest = json.loads((output / 'release.json').read_text())
    for name, expected in manifest['sources'].items():
        if digest(output / 'source' / name) != expected:
            raise ValueError('Frozen source changed: ' + name)
    return manifest


def xcode_args(output, scheme, destination, derived):
    manifest = release_input(output)
    return ['/usr/bin/caffeinate', '-i', '/usr/bin/xcodebuild', '-project',
            str(output / 'source/ToughTrial.xcodeproj'), '-scheme', scheme,
            '-configuration', 'Release', '-destination', destination, '-derivedDataPath', str(derived),
            '-jobs', '4', '-skipPackageUpdates', '-disableAutomaticPackageResolution',
            'CURRENT_PROJECT_VERSION=' + manifest['build']]


def archive(output, derived):
    config = configuration()
    profiles(config)
    with signing(config):
        run(xcode_args(output, 'ToughTrial', 'generic/platform=iOS', derived) +
            ['-archivePath', str(output / 'ToughTrial.xcarchive'),
             'OTHER_CODE_SIGN_FLAGS=--keychain ' + config['keychain'], 'archive'])
    app = output / 'ToughTrial.xcarchive/Products/Applications/ToughTrial.app'
    validate_app(plistlib.loads((app / 'Info.plist').read_bytes()), release_input(output)['build'])
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)])


def export(output):
    config = configuration()
    profile_map = profiles(config)
    options = {'method': 'app-store-connect', 'destination': 'export', 'signingStyle': 'manual',
               'teamID': config['team_id'], 'signingCertificate': config['signing_identity'],
               'manageAppVersionAndBuildNumber': False,
               'provisioningProfiles': {key: value['UUID'] for key, value in profile_map.items()}}
    path = output / 'ExportOptions.plist'
    path.write_bytes(plistlib.dumps(options))
    with signing(config):
        run(['/usr/bin/caffeinate', '-i', '/usr/bin/xcodebuild', '-exportArchive',
             '-archivePath', str(output / 'ToughTrial.xcarchive'), '-exportPath', str(output / 'export'),
             '-exportOptionsPlist', str(path)])
    verify_export(output)


def verify_export(output):
    ipa = verify_ipa(output)
    config = configuration()
    with tempfile.TemporaryDirectory(prefix='tt-export-verification-') as temporary:
        run(['/usr/bin/ditto', '-x', '-k', str(ipa), temporary])
        app = Path(temporary) / 'Payload/ToughTrial.app'
        run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)])
        for bundle, product in [(BUNDLE_ID, app), (BUNDLES[1], app / 'PlugIns/ToughTrialLiveActivity.appex')]:
            certificate_prefix = Path(temporary) / bundle
            run(['/usr/bin/codesign', '--display', '--extract-certificates=' + str(certificate_prefix), str(product)])
            certificate = Path(str(certificate_prefix) + '0').read_bytes()
            if hashlib.sha1(certificate).hexdigest().upper() != config['signing_identity']:
                raise ValueError('Export signed by an unexpected certificate')
            validate_profile(profile_content(product / 'embedded.mobileprovision'), config['team_id'], bundle, certificate)
    json_write(output / 'export-verified.json', {'ipa_sha256': digest(ipa),
               'identity': config['signing_identity'], 'both_profiles_and_signatures_verified': True})


def verify_ipa(output):
    build = release_input(output)['build']
    candidates = list((output / 'export').glob('*.ipa'))
    if len(candidates) != 1:
        raise ValueError('Expected exactly one IPA')
    path = candidates[0]
    with zipfile.ZipFile(path) as ipa:
        validate_app(plistlib.loads(ipa.read('Payload/ToughTrial.app/Info.plist')), build)
        validate_app(plistlib.loads(ipa.read('Payload/ToughTrial.app/PlugIns/ToughTrialLiveActivity.appex/Info.plist')),
                     build, BUNDLES[1])
    return path


def status(output):
    build = release_input(output)['build']
    query = urllib.parse.urlencode({'filter[app]': APP_ID, 'filter[version]': build})
    data = request('/v1/builds?' + query)
    json_write(output / 'apple-status.json', data)
    print(json.dumps(data, indent=2))
    return data


def upload(output):
    config = configuration()
    ipa = verify_ipa(output)
    verified = json.loads((output / 'export-verified.json').read_text())
    if verified['ipa_sha256'] != digest(ipa) or verified['identity'] != config['signing_identity']:
        raise ValueError('IPA changed since signature verification')
    receipt = output / 'upload-attempt.json'
    if receipt.exists():
        raise ValueError('Upload already attempted. Query Apple status; do not automatically retry.')
    if status(output)['data']:
        raise ValueError('This build already exists on Apple')
    attempt = {'ipa_sha256': digest(ipa), 'state': 'started', 'time': datetime.datetime.now(datetime.timezone.utc).isoformat()}
    with receipt.open('x') as file:
        json.dump(attempt, file, indent=2)
    environment = dict(os.environ, API_PRIVATE_KEYS_DIR=str(Path(config['key_path']).parent))
    run(['/usr/bin/caffeinate', '-i', '/usr/bin/xcrun', 'altool', '--upload-package', str(ipa),
         '--api-key', config['key_id'], '--api-issuer', config['issuer_id']], env=environment)
    attempt['state'] = 'upload-command-succeeded-awaiting-apple'
    json_write(receipt, attempt)


def mac(output, derived):
    run(xcode_args(output, 'ToughTrialMac', 'platform=macOS', derived) +
        ['build', 'ARCHS=arm64', 'ONLY_ACTIVE_ARCH=YES', 'CODE_SIGN_IDENTITY=-', 'CODE_SIGN_STYLE=Manual'])
    app = derived / 'Build/Products/Release/ToughTrialMac.app'
    build = release_input(output)['build']
    validate_app(plistlib.loads((app / 'Contents/Info.plist').read_bytes()), build, BUNDLE_ID + '.mac')
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)])
    signature = run(['/usr/bin/codesign', '-dv', str(app)], capture_output=True).stderr.decode()
    if 'Signature=adhoc' not in signature:
        raise ValueError('Mac package must use the existing ad-hoc signing policy')
    package = output / ('ToughTrialMac-1.0-' + build + '.zip')
    run(['/usr/bin/ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', str(app), str(package)])
    with zipfile.ZipFile(package) as zipped:
        if zipped.testzip():
            raise ValueError('Mac ZIP integrity failure')
    json_write(output / 'mac-package.json', {'path': str(package), 'sha256': digest(package), 'signing': 'ad-hoc'})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('stage', choices=['install-profiles', 'prepare', 'archive', 'export', 'verify-export', 'upload', 'status', 'mac'])
    parser.add_argument('--output', type=Path)
    parser.add_argument('--source', type=Path)
    parser.add_argument('--source-manifest', type=Path)
    parser.add_argument('--build')
    parser.add_argument('--app-store', action='store_true', help='Freeze the restricted iOS App Store feature scope')
    parser.add_argument('--derived', type=Path)
    parser.add_argument('--profiles', nargs=2)
    args = parser.parse_args()
    if args.stage == 'install-profiles':
        if not args.profiles: parser.error('--profiles MAIN EXTENSION required')
        install_profiles(args.profiles)
        return
    if args.output is None: parser.error('--output required')
    output = args.output.resolve()
    if args.stage == 'prepare':
        if not args.source or not args.build or not args.source_manifest:
            parser.error('--source, --source-manifest and --build required')
        prepare(args.source.resolve(), output, args.build, args.source_manifest.resolve(), args.app_store)
    elif args.stage in ('archive', 'mac'):
        if not args.derived: parser.error('--derived required')
        globals()[args.stage](output, args.derived.resolve())
    else:
        globals()[args.stage.replace('-', '_')](output)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print(type(error).__name__ + ': ' + str(error), file=sys.stderr)
        sys.exit(1)
