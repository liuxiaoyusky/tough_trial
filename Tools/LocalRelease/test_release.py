import datetime
import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from apple_api import private_file, request
from release import validate_profile, validate_app, upload, release_input, signing


class ReleaseTests(unittest.TestCase):
    def profile(self):
        return {'TeamIdentifier':['TEAM'], 'ExpirationDate':datetime.datetime.now()+datetime.timedelta(days=1),
                'DeveloperCertificates':[b'cert'], 'Entitlements':{'application-identifier':'TEAM.com.skyliu.toughtrial','get-task-allow':False}}

    def test_profile_accepts_matching_distribution(self):
        validate_profile(self.profile(), 'TEAM', 'com.skyliu.toughtrial', b'cert')

    def test_profile_rejects_other_app_team_certificate_and_expiry(self):
        for field,value in [('TeamIdentifier',['OTHER']),('DeveloperCertificates',[b'other']),('ExpirationDate',datetime.datetime(2000,1,1))]:
            p=self.profile(); p[field]=value
            with self.assertRaises(ValueError): validate_profile(p,'TEAM','com.skyliu.toughtrial',b'cert')
        with self.assertRaises(ValueError): validate_profile(self.profile(),'TEAM','other',b'cert')

    def test_profile_rejects_development_or_device_distribution(self):
        p=self.profile(); p['Entitlements']['get-task-allow']=True
        with self.assertRaises(ValueError): validate_profile(p,'TEAM','com.skyliu.toughtrial',b'cert')
        p=self.profile(); p['ProvisionedDevices']=['device']
        with self.assertRaises(ValueError): validate_profile(p,'TEAM','com.skyliu.toughtrial',b'cert')

    def test_app_rejects_wrong_bundle_or_build(self):
        for data in [{'CFBundleIdentifier':'other','CFBundleVersion':'34'},{'CFBundleIdentifier':'com.skyliu.toughtrial','CFBundleVersion':'33'}]:
            with self.assertRaises(ValueError): validate_app(data,'34')

    def test_private_file_rejects_world_readable(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'key'; p.write_text('synthetic'); p.chmod(0o644)
            with self.assertRaises(ValueError): private_file(p)
            p.chmod(0o600); self.assertEqual(private_file(p),p)

    def test_api_rejects_external_destination_before_credentials(self):
        with patch('apple_api.configuration') as config:
            for path in ['https://example.com','//example.com','/v1/apps\nX:bad']:
                with self.assertRaises(ValueError): request(path)
            config.assert_not_called()

    def test_source_drift_is_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); (folder/'source').mkdir()
            (folder/'source/input').write_text('changed')
            (folder/'release.json').write_text(json.dumps({'sources': {'input': hashlib.sha256(b'reviewed').hexdigest()}}))
            with self.assertRaises(ValueError): release_input(folder)

    def test_upload_rejects_changed_ipa_without_network(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); ipa = folder/'app.ipa'; ipa.write_bytes(b'changed')
            (folder/'export-verified.json').write_text(json.dumps({'ipa_sha256': 'original', 'identity': 'identity'}))
            with patch('release.configuration', return_value={'signing_identity':'identity'}), \
                 patch('release.verify_ipa', return_value=ipa), patch('release.status') as status:
                with self.assertRaises(ValueError): upload(folder)
                status.assert_not_called()

    def test_uncertain_upload_is_not_repeated(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); ipa = folder/'app.ipa'; ipa.write_bytes(b'ipa')
            (folder/'export-verified.json').write_text(json.dumps({'ipa_sha256': hashlib.sha256(b'ipa').hexdigest(), 'identity':'identity'}))
            (folder/'upload-attempt.json').write_text('{"state":"started"}')
            with patch('release.configuration', return_value={'signing_identity':'identity'}), \
                 patch('release.verify_ipa', return_value=ipa), patch('release.status') as status:
                with self.assertRaises(ValueError): upload(folder)
                status.assert_not_called()

    def test_signing_failure_relocks_keychain_and_omits_password_from_argv(self):
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); kc = folder/'signing.keychain-db'; kc.touch(); kc.chmod(0o600)
            password = folder/'password'; password.write_text('synthetic-secret'); password.chmod(0o600)
            config = {'keychain': str(kc), 'keychain_password_file': str(password)}
            with patch('release.CONFIG', folder/'config.json'), patch('release.unlock') as unlock, patch('release.run') as run:
                run.return_value.stdout = str(kc).encode()
                with self.assertRaises(RuntimeError):
                    with signing(config): raise RuntimeError('synthetic build failure')
                unlock.assert_called_once_with(str(kc), 'synthetic-secret')
                run.assert_called_with(['/usr/bin/security','lock-keychain',str(kc)],capture_output=True)
                self.assertNotIn('synthetic-secret', str(run.call_args_list))


if __name__ == '__main__': unittest.main()
