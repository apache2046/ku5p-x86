/* script of docs/index.html and docs/en/index.html */
{
const D=document,R=D.documentElement,zh=R.lang.startsWith('zh');
D.getElementById('theme')?.addEventListener('click',()=>{const dark=R.dataset.theme?R.dataset.theme==='dark':matchMedia('(prefers-color-scheme:dark)').matches,t=dark?'light':'dark';R.dataset.theme=t;try{localStorage.setItem('theme',t)}catch{}});
const shot=D.getElementById('shot'),cap=D.getElementById('shotcap'),TH=[...D.querySelectorAll('.thumbs a')];
for(const a of TH)a.addEventListener('click',e=>{if(e.metaKey||e.ctrlKey||e.shiftKey)return;e.preventDefault();for(const x of TH)x.removeAttribute('aria-current');a.setAttribute('aria-current','true');shot.src=a.getAttribute('href');shot.width=a.dataset.w;shot.height=a.dataset.h;shot.alt=a.dataset.n;const s=D.createElement('strong');s.textContent=a.dataset.n;cap.replaceChildren(s,' '+a.dataset.d)});
for(const p of D.querySelectorAll('pre.sh')){const w=D.createElement('div'),b=D.createElement('button');w.className='cw';b.className='cp';b.type='button';b.textContent=zh?'复制':'Copy';p.replaceWith(w);w.append(p,b);b.addEventListener('click',async()=>{try{await navigator.clipboard.writeText(p.textContent);b.textContent=zh?'已复制':'Copied'}catch{const r=D.createRange();r.selectNodeContents(p);const s=getSelection();s.removeAllRanges();s.addRange(r);b.textContent=zh?'已选中':'Selected'}setTimeout(()=>b.textContent=zh?'复制':'Copy',1600)})}
}
if(document.querySelector('.toc')){
const tip=document.getElementById('tip'),D=document;
const show=(x,y,t)=>{tip.textContent=t;tip.style.opacity=1;const r=tip.getBoundingClientRect();tip.style.left=Math.min(innerWidth-r.width-8,Math.max(8,x+14))+'px';tip.style.top=Math.max(8,y-r.height-12)+'px'};
D.addEventListener('pointermove',e=>{const t=e.target.closest?.('[data-t]');t?show(e.clientX,e.clientY,t.dataset.t):tip.style.opacity=0});
D.addEventListener('pointerdown',e=>{const t=e.target.closest?.('[data-t]');if(t)show(e.clientX,e.clientY,t.dataset.t)});
for(const p of D.querySelectorAll('.pick')){const box=D.getElementById(p.dataset.f),set=v=>{for(const x of box.querySelectorAll('[data-g]'))x.hidden=v!=='全部'&&x.dataset.g!==v;for(const b of p.children)b.setAttribute('aria-pressed',b.dataset.v===v)};set(p.querySelector('[aria-pressed=true]').dataset.v);p.addEventListener('click',e=>{const b=e.target.closest('button');b&&set(b.dataset.v)})}
const H=[...D.querySelectorAll('.part,.part h3')],L=new Map([...D.querySelectorAll('nav a')].map(a=>[a.closest('.bar')?'q'+a.hash:a.hash,a]));let on=[];
const spy=()=>{let p=null,s=null;for(const h of H){if(h.getBoundingClientRect().top>120)break;if(h.tagName==='SECTION'){p=h;s=null}else s=h}for(const a of on)a.classList.remove('on');on=[p&&L.get('#'+p.id),p&&L.get('q#'+p.id),s&&L.get('#'+s.id)].filter(Boolean);for(const a of on)a.classList.add('on');const a=on.at(-1),t=D.querySelector('.toc');if(a&&t&&t.contains(a)){const r=a.getBoundingClientRect();if(r.top<40||r.bottom>innerHeight-40)t.scrollTop+=r.top-innerHeight/2}};
let w=0;addEventListener('scroll',()=>{if(!w)w=requestAnimationFrame(()=>{w=0;spy()})},{passive:true});spy();
}
