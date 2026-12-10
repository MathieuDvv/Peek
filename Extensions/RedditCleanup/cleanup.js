(() => {
  const promo = 'div:is(.configured-xpromo, #configured-xpromo, [id^="configured-xpromo-"])';
  const scrollLock = 'rpl-scroll-lock';

  function removePromos(root) {
    if (root.matches?.(promo)) {
      root.remove();
      return;
    }
    root.querySelectorAll?.(promo).forEach(element => element.remove());
  }

  function unlockBody() {
    const body = document.body;
    if (body?.classList.contains(scrollLock)) {
      body.classList.remove(scrollLock);
    }
  }

  const observer = new MutationObserver(records => {
    unlockBody();
    for (const record of records) {
      if (record.type === 'attributes') {
        if (record.target.matches(promo)) {
          record.target.remove();
        }
      } else {
        record.addedNodes.forEach(removePromos);
      }
    }
  });

  observer.observe(document, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ['class', 'id']
  });
  removePromos(document);
  unlockBody();
})();
