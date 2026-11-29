"""Run the approved cafe gift workflows sequentially against a local ComfyUI."""

import argparse
import copy
import json
from pathlib import Path
import time
import urllib.error
import urllib.request


API = 'http://127.0.0.1:8188'
ORIGINAL_SEEDS = {'heart': 240, 'candy': 241, 'star': 242}
IDENTITY = (
    'One continuous locked portrait shot of the same black-and-white puppy hostess '
    'at the same cafe counter. Preserve the exact face, marks, warm soft fur, iris color, '
    'framing, lighting, wispy whiskers and cafe background from both reference frames. '
    'Start and finish with the original composition and at-rest head and paws. '
)
CONSTRAINTS = (
    ' Keep the two real canine front paws and the original size and body proportions. '
    'No humans, hands, extra paws, overlays, props, words, cuts, zooms, description, or sound.'
)


def get_json(route):
    with urllib.request.urlopen(API + route, timeout=12) as response:
        return json.load(response)


def wait_ready():
    for _ in range(220):
        try:
            return get_json('/system_stats')
        except OSError:
            time.sleep(5)
    raise SystemExit('ComfyUI did not become ready.')


def prepare(workflow, action):
    tag = f'PawLive_Daxiong_Cafe_{action["id"].replace("-", "_")}'
    graph = copy.deepcopy(workflow)
    inputs = graph['prompt']['5']['inputs']
    cup = (' Keep the original mug upright at all times, and put it back in precisely the original place.'
           if action.get('moves_cup') else ' Keep the ivory embossed paw-print cup upright and completely motionless on the table.')
    inputs['prompt'] = IDENTITY + action['prompt'] + cup + CONSTRAINTS
    inputs['length'] = action.get('frames', 100)
    # 分辨率由动作自带（每维必须是 32 的倍数，否则 H3 的 latents 整形会报 invalid for input of size）
    if 'width' in action and 'height' in action:
        for dim in ('width', 'height'):
            if action[dim] % 32:
                raise ValueError(f'{dim}={action[dim]} is not a multiple of 32')
        inputs['width'] = action['width']
        inputs['height'] = action['height']
    nodes = graph['prompt']
    if 'reference' in action:
        nodes['1']['inputs']['image'] = action['reference']
    if 'guide' in action:
        guide = action['guide']
        if not 0 < guide['frame'] < inputs['length'] - 1:
            raise ValueError('The pose guide must be between the first and last frames.')
        nodes['14'] = {'class_type': 'LoadImage', 'inputs': {'image': guide['image']}}
        nodes['15'] = {'class_type': 'MiniMaxH3AddGuide', 'inputs': {
            'positive': ['5', 0], 'latent': ['5', 1], 'vae': ['4', 0],
            'frame_idx': guide['frame'], 'image': ['14', 0],
        }}
        nodes['6']['inputs']['conditioning'] = ['15', 0]
    seed = action.get('seed', ORIGINAL_SEEDS.get(action['id']))
    if seed is None:
        raise ValueError(f'Missing seed for {action["id"]}.')
    graph['prompt']['7']['inputs']['noise_seed'] = seed
    graph['prompt']['13']['inputs']['filename_prefix'] = tag
    return tag, graph


def render(workflow, action, root):
    tag, graph = prepare(workflow, action)
    receipt = root / f'{action["id"]}.prompt-id'
    if receipt.exists():
        task = receipt.read_text().strip()
    else:
        submit = urllib.request.Request(API + '/prompt', data=json.dumps(graph).encode(), headers={'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(submit, timeout=30) as response:
                task = json.load(response)['prompt_id']
        except urllib.error.HTTPError as error:
            raise RuntimeError(error.read().decode()[:2000]) from error
        receipt.write_text(task + '\n')
    started = time.monotonic()
    print(f'{action["id"]} task={task}', flush=True)
    last_report = -1
    while time.monotonic() - started < 3600:   # 768x1344x107 实测 >1021s，1050 会误杀
        history = get_json(f'/history/{task}').get(task)
        if history:
            if history['status']['status_str'] != 'success':
                errors = [entry.get('exception_message') for name, entry in history['status'].get('messages', []) if name == 'execution_error']
                raise RuntimeError(str(errors))
            clips = list((root / 'comfy/output').glob(tag + '_[0-9]*.mp4'))
            if len(clips) != 1:
                raise RuntimeError(f'Expected one finished MP4, found {len(clips)}.')
            print(f'{action["id"]} output={clips[0]} elapsed={time.monotonic()-started:.1f}s', flush=True)
            return
        elapsed = int(time.monotonic() - started)
        if elapsed // 60 > last_report:
            last_report = elapsed // 60
            print(f'{action["id"]} waiting={elapsed}s', flush=True)
        time.sleep(5)
    raise RuntimeError(f'Timed out waiting for {task}; no duplicate submission.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--actions', type=Path, help='Override the action definitions in the remote working directory.')
    parser.add_argument('--workflow', type=Path, help='Override the workflow JSON in the remote working directory.')
    parser.add_argument('--only', action='append', help='Process only this action ID. Repeat for multiple actions.')
    parser.add_argument('--dry-run', action='store_true', help='Validate and print requested work without connecting to ComfyUI.')
    args = parser.parse_args()
    root = args.root
    workflow_path = args.workflow or (root / 'daxiong-h3-api.json')
    actions_path = args.actions or (root / 'daxiong_h3_cafe_actions.json')
    workflow = json.loads(workflow_path.read_text(encoding='utf-8'))
    actions = json.loads(actions_path.read_text(encoding='utf-8'))
    if args.only:
        selected = set(args.only)
        unknown = selected.difference(action['id'] for action in actions)
        if unknown:
            parser.error(f'Unknown action IDs: {", ".join(sorted(unknown))}')
        actions = [action for action in actions if action['id'] in selected]
    inputs = workflow['prompt']['5']['inputs']
    assert inputs['first_frame'] == inputs['last_frame'] == ['1', 0]
    for action in actions:
        for reference in (action.get('reference'), action.get('guide', {}).get('image')):
            if reference and not (root / reference).is_file():
                parser.error(f'Missing image for {action["id"]}: {root / reference}')
    if args.dry_run:
        for action in actions:
            tag, graph = prepare(workflow, action)
            frames = graph['prompt']['5']['inputs']['length']
            aligned_frames = 5 + ((frames - 5 + 16) // 17) * 17
            print(f'{tag}: requested={frames} frames, aligned={aligned_frames} frames, {aligned_frames / 24:.2f}s at 24 fps')
            print(f'  first/last: {graph["prompt"]["1"]["inputs"]["image"]}')
            if 'guide' in action:
                print(f'  pose guide: frame {action["guide"]["frame"]}, {action["guide"]["image"]}')
        return
    wait_ready()
    for action in actions:
        render(workflow, action, root)


if __name__ == '__main__':
    main()
