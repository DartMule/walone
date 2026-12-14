"""Проверки пагинации и лимита собственного скрипта каталога VK без сети."""
import json
from pathlib import Path
import shutil
import subprocess
import unittest


@unittest.skipUnless(shutil.which('node'), 'Нужен Node.js для выполнения JS')
class VkCatalogTest(unittest.TestCase):
    def run_catalog(self, limit):
        source = (Path(__file__).parent / 'resource_sources/import/catalogScript.js').read_text()
        script = r'''
const assert = require('node:assert/strict');
const run = new (Object.getPrototypeOf(async function(){}).constructor)(
  'targetOwnerID', 'targetID', 'accessKey', 'isPlaylist', 'trackLimit', SOURCE);
global.window = {vk: {id: 123}};
global.location = {hostname: 'm.vk.ru'};
global.document = {cookie: '', title: 'VK', querySelector: () => null,
  createElement: () => ({set innerHTML(s) {this.value = s;}})};
global.setTimeout = (fn, delay) => delay < 20000 ? (fn(), 0) : 0;
global.clearTimeout = () => {};
const offsets = [];
global.fetch = async (url, {body}) => {
  assert.equal(body.get('type'), 'playlist');
  assert.equal(body.get('playlist_id'), '-1');
  assert.equal(body.get('owner_id'), '123');
  offsets.push(Number(body.get('offset')));
  const first = offsets.length === 1;
  return {ok: true, text: async () => JSON.stringify({data: [{
    list: first ? [[1,123,'','Первый','Автор',10,0,0,null,1,1029,null,'','//a/b///c'], [2,123,'','Второй','Автор',11]] : [[3,123,'','Третий','Автор',12]],
    hasMore: first, nextOffset: 2000,
  }]})};
};
run('', 'all', '', true, LIMIT).then(result => console.log(JSON.stringify({result, offsets})));
'''.replace('SOURCE', json.dumps(source)).replace('LIMIT', str(limit))
        result = subprocess.run(['node', '-e', script], text=True, capture_output=True, check=True)
        return json.loads(result.stdout)

    def test_single_track_from_player_without_dom_row(self):
        source = (Path(__file__).parent / 'resource_sources/import/catalogScript.js').read_text()
        script = r'''
const run = new (Object.getPrototypeOf(async function(){}).constructor)(
  'targetOwnerID', 'targetID', 'accessKey', 'isPlaylist', 'trackLimit', SOURCE);
global.window = {getAudioPlayer: () => ({getCurrentAudio: () =>
  ({id: 42, owner_id: -7, title: 'Песня', duration: 123, url: 'https://example.com/song'})})};
global.document = {querySelectorAll: () => [],
  createElement: () => ({set innerHTML(s) {this.value = s;}})};
global.setTimeout = fn => fn();
run('-7', '42', '', false, 1).then(result => console.log(JSON.stringify(result)));
'''.replace('SOURCE', json.dumps(source))
        result = subprocess.run(['node', '-e', script], text=True, capture_output=True, check=True)
        self.assertEqual(json.loads(result.stdout)['tracks'][0]['title'], 'Песня')

    def test_single_track_from_page_response(self):
        imports = Path(__file__).parent / 'resource_sources/import'
        script = r'''
const assert = require('node:assert/strict');
const run = new (Object.getPrototypeOf(async function(){}).constructor)(
  'targetOwnerID', 'targetID', 'accessKey', 'isPlaylist', 'trackLimit', CATALOG);
const previous = {id: 42, owner_id: 8, title: 'Песня', duration: 123};
const track = {...previous, owner_id: -7, url: 'https://example.com/song', extra: 'private'};
global.location = {origin: 'https://vk.ru', pathname: '/audio-7_42_key'};
global.document = {querySelectorAll: () => [],
  createElement: () => ({set innerHTML(s) {this.value = s;}})};
global.setTimeout = fn => fn();
const fetch = async (url, items) => ({url, clone: () => ({json: async () => ({response: items})})});
global.window = {fetch, getAudioPlayer: () => ({getCurrentAudio: () => previous})};
window.top = window;
(async () => {
  TRACK_SCRIPT
  const endpoint = 'https://web.api.vk.ru/method/audio.getById';
  await window.fetch(endpoint + 'Other', [track]);
  await window.fetch('https://example.org/method/audio.getById', [track]);
  await window.fetch(endpoint, [previous, {...track, id: 43}]);
  assert.equal((await run('-7', '42', 'key', false, 1)).reason, 'missing');
  await window.fetch(endpoint, [previous, track]);
  const result = await run('-7', '42', 'key', false, 1);
  assert.equal(result.tracks.length, 1);
  assert.equal(result.tracks[0].ownerID, '-7');
  assert.equal(result.tracks[0].raw.url, track.url);
  assert.equal(result.tracks[0].raw.extra, undefined);
  assert.equal(window.fetch, fetch);
  TRACK_SCRIPT
  await window.fetch(endpoint, [{...track, url: '', content_restricted: 1}]);
  assert.equal((await run('-7', '42', 'key', false, 1)).reason, 'restricted');
  assert.equal(window.fetch, fetch);
})();
'''.replace('CATALOG', json.dumps((imports / 'catalogScript.js').read_text()))
        script = script.replace('TRACK_SCRIPT', (imports / 'trackScript.js').read_text())
        subprocess.run(['node', '-e', script], text=True, check=True)

    def test_limit_stops_before_second_page(self):
        data = self.run_catalog(1)
        self.assertEqual(len(data['result']['tracks']), 1)
        self.assertTrue(data['result']['tracks'][0]['noPlaybackData'])
        self.assertEqual(data['offsets'], [0])
        self.assertEqual(data['result']['name'], 'Моя музыка VK')
        self.assertEqual(data['result']['ownerID'], '123')

    def test_unlimited_uses_server_offset(self):
        data = self.run_catalog(0)
        self.assertEqual(len(data['result']['tracks']), 3)
        self.assertEqual(data['offsets'], [0, 2000])


if __name__ == '__main__':
    unittest.main()
