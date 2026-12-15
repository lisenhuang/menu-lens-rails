import {escape, icon} from './ui.js';

export function placeField(field,value,confirming=false) {
  const name=field==='name';
  const id=confirming?'confirmed-address':'restaurant-'+field;
  const label=name?'Restaurant name':confirming?'Restaurant street address':'Restaurant address';
  return `<div class="field place-field">
    <label for="${id}">${label}${name || confirming?'':' <span class="field-hint">Optional</span>'}</label>
    <div class="place-input">${icon(name?'search':'pin')}
      <input class="control" data-place-field="${field}" id="${id}" ${name?'required maxlength="180"':'maxlength="400"'}
        role="combobox" aria-expanded="false" aria-controls="${id}-options" aria-autocomplete="list"
        autocomplete="off" enterkeyhint="search" value="${escape(value)}"
        placeholder="${name?'e.g. Ortega Fish Shack':'Street address, city'}">
      ${name?'':'<span class="control address-preview" aria-hidden="true">'+escape(value)+'</span>'}
    </div>
    <p class="field-hint" role="status"></p>
    <div class="search-results" id="${id}-options" role="listbox" aria-label="${label} suggestions"></div>
    <div class="place-credits"></div>
  </div>`;
}

export function credits(places,showGoogle=true) {
  let html=showGoogle ? '<span class="maps-attribution" translate="no">Google Maps</span>' : '';
  const providers=new Map(places.flatMap(p=>p.attributions || []).map(a=>[a.provider,a.providerUri]));
  for (const [name,url] of providers) {
    if (!name) continue;
    html+=/^https?:\/\//.test(url) ?
      `<a class="maps-attribution" href="${escape(url)}" target="_blank" rel="noopener noreferrer">${escape(name)}</a>` :
      `<span class="maps-attribution">${escape(name)}</span>`;
  }
  return html;
}

export function bindPlaceSearch(form,state,api,onChange) {
  const inputs=Object.fromEntries([...form.querySelectorAll('[data-place-field]')].map(input=>[input.dataset.placeField,input]));
  function changed() {
    form.querySelector('.address-preview').textContent=state.address;
    onChange();
  }
  let current, timer, resolving=false;
  function dismiss() {
    clearTimeout(timer);
    resolving=false;
    if (!current) return;
    const {input,list,status,attribution}=current;
    input.setAttribute('aria-expanded','false');
    input.removeAttribute('aria-activedescendant');
    list.replaceChildren();
    status.textContent='';
    status.classList.remove('sr-only');
    attribution.replaceChildren();
    current=null;
  }
  for (const [field,input] of Object.entries(inputs)) {
    const wrapper=input.closest('.place-field');
    const list=wrapper.querySelector('[role=listbox]');
    const status=wrapper.querySelector('[role=status]');
    const attribution=wrapper.querySelector('.place-credits');
    let sessionToken, composing=false;
    const valid=search=>current===search && input.isConnected && !input.matches(':disabled');

    async function select(search,place) {
      if (!valid(search) || resolving) return;
      // A selection ends the Google session. Later edits start a new one.
      sessionToken=null;
      dismiss();
      current=search;
      resolving=true;
      status.textContent='Getting the full address…';
      try {
        const details=await api('/places/details',{ticket:place.ticket,sessionToken:search.token},15000);
        if (!valid(search)) return;
        const address=details.address || '';
        if (field==='name') state.name=inputs.name.value=place.name;
        state.address=inputs.address.value=address;
        // An address can be shared by multiple businesses. Only identify a venue by a business selection.
        state.place={field,id:field==='name' ? details.id : undefined,lat:details.lat,lng:details.lng,
          attributions:details.attributions};
        dismiss();
        if (address) status.classList.add('sr-only');
        status.textContent=address?'Address filled in.':'Add the street address if you know it.';
        changed();
        if (field==='address' && input===document.activeElement) input.blur();
      } catch {
        if (!valid(search)) return;
        dismiss();
        status.textContent='Couldn’t load this address. Try again or enter it yourself.';
      }
    }

    async function suggest(search) {
      if (!valid(search) || search.started) return;
      search.started=true;
      status.textContent='Searching…';
      try {
        const {places,source}=await api('/places/autocomplete',{field,query:search.query,sessionToken:search.token},15000);
        if (!valid(search)) return;
        if (!places.length) {
          status.textContent=source==='unavailable' ? 'Google Maps is unavailable. Enter the details yourself.' :
            'No matches. Try adding a suburb or enter the details yourself.';
          return;
        }
        search.places=places;
        status.textContent=places.length===1?'1 suggestion':places.length+' suggestions';
        status.classList.add('sr-only');
        list.innerHTML=places.map((place,i)=>`<button type="button" role="option" tabindex="-1"
          aria-selected="false" id="${input.id}-option-${i}" class="place-result">${icon('pin')}
          <span><strong>${escape(place.name)}</strong>
          <small>${escape(place.address)}</small></span></button>`).join('');
        attribution.innerHTML=credits(places);
        input.setAttribute('aria-expanded','true');
        [...list.children].forEach((option,i)=>{
          option.onpointerdown=event=>event.preventDefault();
          option.onclick=()=>select(search,places[i]);
        });
      } catch {
        if (valid(search)) status.textContent='Suggestions unavailable. Enter the details yourself.';
      }
    }

    function schedule(delay) {
      dismiss();
      status.classList.remove('sr-only');
      status.textContent='';
      const query=input.value.trim();
      if (query.length<2) return;
      if (state.config?.places===false) {
        status.textContent='Google Maps is unavailable. Enter the details yourself.';
        return;
      }
      sessionToken ||= crypto.randomUUID();
      const search=current={input,list,status,attribution,query,token:sessionToken,index:-1};
      timer=setTimeout(()=>suggest(search),delay);
    }
    input.oninput=event=>{
      state[field]=input.value;
      if (field==='name' && state.place?.field==='name') state.address=inputs.address.value='';
      if (field==='address' || state.place?.field==='name') state.place=null;
      if (!input.value.trim()) sessionToken=null;
      changed();
      if (event.isComposing || composing) dismiss();
      else schedule(400);
    };
    // Wait until the input method commits the characters, including on mobile keyboards.
    input.oncompositionstart=()=>{composing=true;dismiss();};
    input.oncompositionend=()=>{composing=false;schedule(400);};
    input.onfocus=()=>{
      if (current && current.input!==input && !resolving) dismiss();
    };
    input.onblur=event=>{
      // Hiding a phone keyboard can blur the field before a result receives its click.
      if (current?.input===input && event.relatedTarget && !wrapper.contains(event.relatedTarget) && !resolving) dismiss();
    };
    input.onkeydown=event=>{
      if (composing || event.isComposing || event.keyCode===229) return;
      const search=current?.input===input ? current : null;
      if (event.key==='Escape' && search) {
        event.preventDefault();
        dismiss();
      } else if (event.key==='Enter') {
        event.preventDefault();
        if (resolving) return;
        if (search?.index>=0) select(search,search.places[search.index]);
        else if (search) suggest(search);
        else schedule(0);
      } else if (event.key==='ArrowDown' || event.key==='ArrowUp') {
        if (!list.children.length) {
          if (!resolving && event.key==='ArrowDown') search ? suggest(search) : schedule(0);
          return;
        }
        event.preventDefault();
        const count=list.children.length;
        const next=event.key==='ArrowDown' ? (search.index+1)%count : (search.index<=0?count:search.index)-1;
        list.children[search.index]?.setAttribute('aria-selected','false');
        search.index=next;
        const option=list.children[next];
        option.setAttribute('aria-selected','true');
        input.setAttribute('aria-activedescendant',option.id);
        option.scrollIntoView({block:'nearest'});
      }
    };
  }
  return {dismiss,get resolving(){return resolving;}};
}
