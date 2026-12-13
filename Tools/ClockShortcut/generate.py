"""Build the Clock bridge from an Apple Shortcuts editor export.

The last action returns the request receipt only after Create Alarm succeeds.
No network, clipboard, user files, or other app data is accessed by the shortcut.
"""
import copy
import plistlib
from pathlib import Path
import uuid

base = Path(__file__).resolve().parent
workflow = plistlib.loads((base / 'template.plist').read_bytes())
alarm, getter = workflow['WFWorkflowActions']

def get(key):
    action = copy.deepcopy(getter)
    action['WFWorkflowActionParameters'].update(WFDictionaryKey=key, UUID=str(uuid.uuid5(uuid.NAMESPACE_URL, 'toughtrial-clock-v1/' + key)).upper())
    return action

def output(action):
    return {'WFSerializationType': 'WFTextTokenString', 'Value': {'string': '\ufffc', 'attachmentsByRange': {'{0, 1}': {
        'Type': 'ActionOutput', 'OutputUUID': action['WFWorkflowActionParameters']['UUID'], 'OutputName': 'Dictionary Value'}}}}

time = get('time')
name = get('title')
alarm['WFWorkflowActionParameters']['dateComponents'] = output(time)
alarm['WFWorkflowActionParameters']['name'] = output(name)
workflow['WFWorkflowActions'] = [time, name, alarm, get('receipt')]
workflow['WFWorkflowName'] = 'Tough Trial Clock v1'
workflow['WFWorkflowInputContentItemClasses'] = ['WFStringContentItem']
workflow['WFWorkflowOutputContentItemClasses'] = ['WFStringContentItem']
workflow['WFWorkflowHasOutputFallback'] = False
(base / 'Tough Trial Clock v1.unsigned.shortcut').write_bytes(plistlib.dumps(workflow))
print('Generated Clock-only shortcut: time, title, Create Alarm, receipt')
