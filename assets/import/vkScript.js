// Список плейлистов «Моей музыки» VK со страницы мобильного сайта.
// Треки и адреса аудио читают catalogScript.js и resolveScript.js.
(() => {
  if (window !== window.top || window.__waloneVK) return;
  const page = 'https://m.vk.ru/audio?block=my_playlists';
  const signedIn = () =>
    Number(window.vk?.id || (document.cookie.match(/(?:^|;\s*)remixmid=(\d+)/) || [])[1]) > 0;
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

  window.__waloneVK = {
    state() {
      if (!/^(m\.|www\.)?vk\.(ru|com)$/.test(location.hostname) || document.readyState !== 'complete') return null;
      if (!signedIn()) return 'login';
      if (location.hostname === 'm.vk.ru' && location.search.includes('block=my_playlists')) return 'ready';
      location.href = page;
      return null;
    },
    async library() {
      const found = new Map();
      // Страница дорисовывает список при прокрутке.
      for (let quiet = 0, step = 0; quiet < 6 && step < 200; step++) {
        const before = found.size;
        for (const link of document.querySelectorAll('a[href*="/music/playlist/"], a[href*="/music/album/"]')) {
          const id = /\/music\/(?:playlist|album)\/(-?\d+_\d+(?:_[A-Za-z0-9]+)?)/.exec(link.getAttribute('href'))?.[1];
          const name = link.innerText.split('\n').map(line => line.trim()).find(Boolean);
          if (id && name && !found.has(id)) found.set(id, {uri: `vk:playlist:${id}`, name});
        }
        quiet = found.size === before ? quiet + 1 : 0;
        window.scrollTo(0, document.documentElement.scrollHeight);
        await wait(300);
      }
      return [...found.values()];
    },
  };
})();
