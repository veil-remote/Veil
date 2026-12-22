const language = document.querySelector('#language');
const menu = document.querySelector('#menu');
const links = document.querySelector('#links');
const translations = [...document.querySelectorAll('[data-zh], [data-alt]')].map(element => {
  const property = element.hasAttribute('data-alt') ? 'alt' : 'textContent';
  return { element, property, en: element[property], zh: element.dataset.alt || element.dataset.zh };
});

function closeMenu() {
  menu.setAttribute('aria-expanded', 'false');
  links.classList.remove('open');
}

language.addEventListener('click', () => {
  const chinese = document.documentElement.lang === 'en';
  document.documentElement.lang = chinese ? 'zh-CN' : 'en';
  language.setAttribute('aria-label', chinese ? 'Switch to English' : '切换到中文');
  menu.setAttribute('aria-label', chinese ? '菜单' : 'Menu');
  for (const { element, property, en, zh } of translations) {
    element[property] = chinese ? zh : en;
  }
});

menu.addEventListener('click', () => {
  const open = links.classList.toggle('open');
  menu.setAttribute('aria-expanded', String(open));
  if (open) links.querySelector('a').focus({ preventScroll: true });
});
document.addEventListener('click', event => {
  if (!event.target.closest('#menu, #language')) closeMenu();
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape' && links.classList.contains('open')) {
    closeMenu();
    menu.focus();
  }
});
language.hidden = menu.hidden = false;
document.documentElement.classList.add('interactive');

const choices = document.querySelectorAll('.choices button');
for (const choice of choices) {
  choice.addEventListener('click', () => {
    for (const button of choices) {
      const selected = button === choice;
      button.setAttribute('aria-pressed', String(selected));
      document.getElementById(button.getAttribute('aria-controls')).hidden = !selected;
    }
  });
}
