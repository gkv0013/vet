"""Real layout checks. Scrolling inside a table or tab strip is intentional."""
SIZES = [(320, 640), (390, 844), (740, 360), (768, 1024), (1080, 810), (1280, 800), (1440, 960)]


def check_widths(page, name, failures=None):
    for width, height in SIZES:
        page.set_viewport_size(dict(width=width, height=height))
        problems = page.evaluate("""() => {
          const issues = [];
          const root = document.documentElement;
          const modal = document.querySelector('dialog[open]');
          for (const el of [root, modal, modal?.querySelector('.dialog-body')]) {
            if (el && el.scrollWidth > el.clientWidth + 1) issues.push(el.tagName+' overflow '+(el.scrollWidth-el.clientWidth));
          }
          for(const card of document.querySelectorAll('.attention-item')) {
            const b = card.getBoundingClientRect();
            if(b.left < -1 || b.right > root.clientWidth+1 || card.scrollWidth > card.clientWidth+1)
              issues.push('patient card overflow');
            const action = card.querySelector(':scope > button');
            if(action && root.clientWidth <= 540 && action.getBoundingClientRect().height < 44)
              issues.push('small patient card action');
          }
          const scope = modal || document.querySelector('.page-content') || document;
          for (const el of scope.querySelectorAll('input:not([type=hidden]),select,textarea,button')) {
            const r = el.getBoundingClientRect();
            if (!r.width || !r.height || getComputedStyle(el).visibility==='hidden') continue;
            if(!el.getAttribute('aria-label') && !el.getAttribute('aria-labelledby') && !el.title &&
               !el.labels?.length && !el.textContent.trim() && !el.querySelector('[aria-label]'))
              issues.push('missing label '+el.tagName+'.'+el.className);
            if ((r.right < 0 || r.left > root.clientWidth) && !el.closest('table,nav,[role=tablist]')) {
              let parent = el.parentElement;
              while(parent && !['scroll','auto'].includes(getComputedStyle(parent).overflowX)) parent=parent.parentElement;
              if (!parent) issues.push('off-screen '+el.tagName+'.'+el.className);
            }
          }
          return [...new Set(issues)].slice(0,8);
        }""")
        if problems:
            issue = f'{name} at {width}x{height} {problems}'
            if failures is None:
                raise AssertionError(issue)
            failures.append(issue)
            print(issue, flush=True)
