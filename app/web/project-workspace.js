(() => {
  const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const normalize = value => String(value || '').normalize('NFD').replace(/\p{M}/gu, '').replace(/đ/gi, 'd').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
  window.toolButtonBusy = (button, busy) => {
    if (!button) return;
    const icon = button.querySelector('i');
    if (busy && icon && !icon.hasAttribute('data-idle-class')) {
      icon.dataset.idleClass = icon.className;
      icon.className = 'fa-solid fa-spinner fa-spin';
    } else if (!busy && icon && icon.hasAttribute('data-idle-class')) {
      icon.className = icon.dataset.idleClass; delete icon.dataset.idleClass;
    }
    button.setAttribute('aria-busy', String(busy));
  };
  window.projectResultTree = structure => !structure ? '' : `<section class="project-result-structure"><h3>Cấu trúc Team và channel</h3><ul class="project-tree"><li><strong>${esc(structure.name)}</strong><small>${structure.teamId ? `Đã tạo Team · ${esc(structure.teamId)}` : 'Chưa xác nhận tạo Team'}</small><ul>${(structure.channels || []).map(c => `<li data-resource-status="${esc(c.status)}"><strong>${esc(c.displayName)}</strong><small>${esc(c.membershipType)}${c.isDefault ? ' · mặc định' : ''} · ${c.status === 'Created' ? 'Đã tạo' : c.status === 'Error' ? 'Lỗi / chưa xác nhận' : 'Chưa tạo / chưa xác nhận'}${c.memberErrors ? ` · ${c.memberErrors} lỗi thành viên` : ''}</small></li>`).join('')}</ul></li></ul></section>`;
  window.createProjectWorkspace = ({api, byId, state, notify, setBusy, showResults, askInAppModal, closeTaskPanel, prepareTask, canSwitch}) => {
    const model = {active:false, source:'', channels:[], selected:new Set(), users:new Map(), status:'idle', channelRequest:0, searchRequest:0, timer:null, job:null, execution:false, requestId:''};
    try { model.requestId = sessionStorage.getItem('teams-project-request') || ''; } catch (_) {}
    const grid = document.createElement('div'); grid.className = 'work-grid project-workspace'; grid.hidden = true;
    grid.innerHTML = `
      <div class="project-selection-stack">
        <section class="panel" id="projectSourcePanel"><header class="panel-head"><div class="step-title"><span class="step-number">01</span><h2>Chọn dự án mẫu</h2></div></header>
          <div class="panel-body project-columns">
            <section><div class="scope-field-head"><label class="field-label" for="projectSourceSearch">Team mẫu (chọn một)</label><span id="projectSourceCount" class="scope-count"></span></div>
              <div class="team-search-row"><div class="input-wrap"><input id="projectSourceSearch" class="text-input" type="search" placeholder="Tên Team…"><i class="fa-solid fa-magnifying-glass search-icon" aria-hidden="true"></i></div><button id="projectClearSource" class="clear-selection-button icon-button" type="button" title="Bỏ chọn Team và kênh" aria-label="Bỏ chọn Team và kênh"><i class="fa-solid fa-filter-circle-xmark" aria-hidden="true"></i></button></div>
              <div class="list-box"><div id="projectSourceList" class="list-scroll project-scroll"></div></div></section>
            <section><div class="scope-field-head"><label class="field-label" for="projectChannelFilter">Channels</label><span id="projectChannelCount" class="scope-count"></span></div>
              <div class="project-channel-controls"><select id="projectChannelFilter" class="channel-filter" aria-label="Lọc loại kênh"><option value="all">All</option><option value="private">Private</option><option value="standard">Standard</option><option value="shared">Shared</option></select><label class="select-all" title="Chọn tất cả kênh đang hiển thị"><input id="projectSelectAllChannels" type="checkbox"> Chọn tất cả</label><button id="projectReloadChannels" class="refresh-members-button icon-button" type="button" title="Tải lại kênh" aria-label="Tải lại kênh"><i class="fa-solid fa-arrows-rotate" aria-hidden="true"></i></button><button id="projectClearChannels" class="clear-selection-button icon-button" type="button" title="Bỏ chọn tất cả kênh" aria-label="Bỏ chọn tất cả kênh"><i class="fa-solid fa-eraser" aria-hidden="true"></i></button></div>
              <div class="list-box"><div id="projectChannelList" class="list-scroll project-scroll"><div class="empty">Chọn một Team để xem các kênh.</div></div></div></section>
          </div></section>
        <section class="panel project-user-panel"><header class="panel-head"><div class="step-title"><span class="step-number">02</span><h2>Chọn người dùng</h2></div><span id="projectUserCount" class="count"></span></header>
          <div class="panel-body project-columns"><section><div class="scope-field-head"><label class="field-label" for="projectUserSearch">Tìm kiếm &amp; chọn</label><span id="projectSearchCount" class="scope-count"></span></div>
            <div class="user-search-row"><div class="input-wrap"><input id="projectUserSearch" class="text-input" type="search" placeholder="Nhập tên hoặc email…" autocomplete="off"><i class="fa-solid fa-magnifying-glass search-icon" aria-hidden="true"></i></div><button id="projectClearUserSearch" class="clear-selection-button icon-button" type="button" title="Xóa tìm kiếm, giữ người đã chọn" aria-label="Xóa tìm kiếm, giữ người đã chọn"><i class="fa-solid fa-filter-circle-xmark" aria-hidden="true"></i></button></div>
            <div id="projectUserResults" class="project-scroll project-search-results"><div class="empty">Nhập ít nhất 2 chữ/số để tìm người dùng.</div></div></section>
            <section class="project-selected-column"><div class="user-selected-head"><h3 class="user-column-title">Người dùng đã chọn</h3><button id="projectClearUsers" class="clear-selection-button icon-button" type="button" title="Bỏ chọn tất cả người dùng" aria-label="Bỏ chọn tất cả người dùng"><i class="fa-solid fa-eraser" aria-hidden="true"></i></button></div><div id="projectSelectedUsers" class="chips project-scroll"></div></section></div></section>
      </div>
      <aside class="panel project-summary"><header class="panel-head"><div class="step-title"><span class="step-number">03</span><h2>Tạo Team mới</h2></div></header><div class="panel-body">
        <div class="project-fields"><label class="field-label" for="projectName">Tên dự án / Team mới</label><input id="projectName" class="text-input" lang="vi" spellcheck="false" maxlength="256" placeholder="Ví dụ: 26CE07-TBA 220kV Đầm Sen"><label class="field-label" for="projectDescription">Mô tả dự án</label><textarea id="projectDescription" class="text-input" lang="vi" spellcheck="false" maxlength="1024" rows="2" placeholder="Nhập mô tả dự án…"></textarea></div>
        <label class="select-all"><input id="projectCopyTopFolders" type="checkbox" checked> Sao chép thư mục cấp đầu tiên</label><small>Chỉ tạo folder cha rỗng; không sao chép thư mục con hoặc file.</small>
        <section class="project-preview"><div class="project-section-head"><h3 id="projectPreviewTitle">Cấu trúc dự án</h3><button id="projectTreeMode" class="project-mode-button" type="button" aria-pressed="false" title="Chuyển sang cây quy trình thực tế"><i class="fa-solid fa-sitemap" aria-hidden="true"></i><span>Kết quả</span></button></div><p id="projectPreviewCounts" class="scope-count"></p><div id="projectSummary" class="project-scroll" tabindex="0" aria-label="Cây cấu trúc dự án"></div></section>
        <section id="projectWorkflow" class="project-workflow"><div class="project-section-head"><h3>Quy trình tạo dự án</h3><span id="projectStepLabel" class="scope-count"></span></div><div id="projectWorkflowSteps" aria-live="polite"></div><progress id="projectChannelProgress" value="0" max="3" aria-label="Tiến độ ba bước tạo dự án"></progress><p id="projectChannelProgressText" role="status"></p><p id="projectProgress" role="status"></p></section>
        <button id="projectCreate" class="primary full-width" type="button"><i class="fa-solid fa-folder-plus" aria-hidden="true"></i> Xác nhận tạo dự án</button><button id="projectResume" type="button" class="full-width" hidden>Tiếp tục theo dõi quy trình</button>
        <button id="projectReuse" type="button" class="full-width" hidden>Tạo dự án khác với cấu hình này</button>
        <div class="project-report-actions"><button id="projectViewReport" type="button" hidden><i class="fa-solid fa-clipboard-list" aria-hidden="true"></i> Báo cáo kết quả</button><button id="projectViewTrace" type="button" disabled><i class="fa-solid fa-terminal" aria-hidden="true"></i> Nhật ký thực thi</button></div>
      </div></aside>`;
    document.querySelector('.password-workspace').after(grid);
    const traceDialog = document.createElement('dialog'); traceDialog.id = 'projectTraceDialog'; traceDialog.setAttribute('aria-labelledby','projectTraceTitle');
    traceDialog.innerHTML = '<header class="modal-head"><div><h2 id="projectTraceTitle">Nhật ký tạo dự án</h2><p id="projectTraceCount" role="status"></p></div><button id="projectTraceClose" class="icon-button" type="button" aria-label="Đóng nhật ký"><i class="fa-solid fa-xmark" aria-hidden="true"></i></button></header><div class="project-trace-content" tabindex="0"><pre id="projectTrace"></pre></div><footer class="modal-foot"><button id="projectTraceDone" type="button">Đóng nhật ký</button></footer>';
    document.body.append(traceDialog);
    const locked = () => !canSwitch();
    const selectedChannels = () => model.channels.filter(c => model.selected.has(c.id));
    const visibleChannels = () => model.channels.filter(c => byId('projectChannelFilter').value === 'all' || c.membershipType === byId('projectChannelFilter').value);
    function tree() {
      const box = byId('projectSummary'), scroll = box.scrollTop;
      const expanded = new Set([...box.querySelectorAll('details[open]')].map(d=>d.dataset.channel));
      let channels = model.requestId && model.job ? model.job.structure.channels : selectedChannels();
      const users = model.requestId && model.job ? model.job.users || [] : [...model.users.values()];
      const name = model.requestId && model.job ? model.job.name : byId('projectName').value || 'Team mới';
      if (model.execution) channels = (model.job?.structure.channels || []).filter(c => c.status === 'Created');
      byId('projectTreeMode').setAttribute('aria-pressed',String(model.execution));
      byId('projectTreeMode').title = model.execution ? 'Chuyển sang kết quả dự kiến' : 'Chuyển sang cây quy trình thực tế';
      byId('projectTreeMode').innerHTML = `<i class="fa-solid ${model.execution ? 'fa-spinner' : 'fa-sitemap'}" aria-hidden="true"></i><span>${model.execution ? 'Quy trình' : 'Kết quả'}</span>`;
      byId('projectPreviewCounts').textContent = `${channels.length} kênh · ${users.length} người · ${users.filter(u=>u.role==='owner').length} Owner`;
      if (model.execution && !model.job?.teamId) box.innerHTML = '<div class="empty">Chưa có nhánh được tạo.<br>Cây sẽ xuất hiện theo tiến trình thực tế.</div>';
      else if (!model.source && !model.job) box.innerHTML = '<div class="empty">Chưa có dự án mẫu.<br>Chọn Team và kênh để xem cấu trúc.</div>';
      else box.innerHTML = `<ul class="project-tree"><li><strong class="project-root"><i class="fa-solid fa-people-group" aria-hidden="true"></i> ${esc(name)}</strong><ul>${channels.map(c=>`<li><details data-channel="${esc(c.id || c.sourceId)}" ${expanded.has(c.id || c.sourceId)?'open':''}><summary><i class="fa-solid ${c.membershipType==='private'?'fa-lock':'fa-hashtag'}" aria-hidden="true"></i> ${esc(c.displayName)} <span class="channel-kind">${esc(c.membershipType)}</span></summary>${model.execution ? '<small>Đã tạo'+(c.memberErrors?` · ${c.memberErrors} lỗi thành viên`:'')+'</small>' : `<ul>${users.map(u=>`<li><span>${esc(u.displayName)}</span><span class="role-badge">${u.role==='owner'?'Owner':'Member'}</span></li>`).join('') || '<li>Chưa chọn người dùng.</li>'}</ul>`}</details></li>`).join('') || '<li class="project-tree-placeholder">Chưa có kênh.</li>'}</ul></li></ul>`;
      box.scrollTop = scroll;
    }
    function workflow() {
      const job=model.job, p=job?.progress, phase=Math.min(3,Math.max(1,job?.phase || 1));
      const total=p?.channelsTotal ?? model.selected.size, created=p?.channelsCreated || 0, failed=p?.channelsFailed || 0;
      const titles=['Tạo Team mới','Thêm người dùng và quyền','Tạo kênh và phân quyền'];
      const details=[job?.teamId?'Team đã được tạo.':job?.done?'Chưa xác nhận tạo Team.':model.requestId?'Đang kiểm tra và khởi tạo Team.':'Kiểm tra thông tin rồi xác nhận tạo dự án.',`${p?.membersAdded||0}/${p?.membersTotal ?? model.users.size} người đã được thêm vào Team.`,`${created}/${total} kênh đã tạo${failed?` · ${failed} lỗi / chưa xác nhận`:''}.`];
      byId('projectStepLabel').textContent=`Bước ${phase}/3`;
      byId('projectWorkflowSteps').innerHTML=`<div class="project-current-step"><span class="project-step-marker">${phase}</span><span><strong>${titles[phase-1]}</strong><small>${details[phase-1]}</small></span></div>`;
      byId('projectChannelProgress').value=job?.done?(job.teamId?3:0):phase-1;
      byId('projectChannelProgressText').textContent=`${created}/${total} kênh đã tạo${failed?` · ${failed} lỗi / chưa xác nhận`:''}${job?.done?' · Đã kết thúc':''}`;
    }
    function update() {
      tree(); workflow();
      const visible=visibleChannels(), count=visible.filter(c=>model.selected.has(c.id)).length;
      byId('projectSelectAllChannels').checked=visible.length>0 && count===visible.length;
      byId('projectSelectAllChannels').indeterminate=count>0 && count<visible.length;
      byId('projectChannelCount').textContent=`${model.selected.size} đã chọn · ${model.channels.length} kênh`;
      byId('projectUserCount').textContent=`${model.users.size} đã chọn`;
      byId('projectCreate').disabled=locked() || !state.connected || model.status!=='ready' || !model.selected.size || !model.users.size || !byId('projectName').value.trim() || !!model.requestId;
      for (const [id,disabled] of [['projectClearSource',!model.source],['projectClearChannels',!model.selected.size],['projectClearUsers',!model.users.size],['projectClearUserSearch',!byId('projectUserSearch').value],['projectSelectAllChannels',model.status!=='ready'||!visible.length],['projectChannelFilter',model.status!=='ready'],['projectReloadChannels',!model.source]]) byId(id).disabled=locked()||disabled;
      byId('projectResume').hidden=!model.requestId;
      byId('projectReuse').hidden=!model.requestId || !model.job?.done;
      byId('projectReuse').disabled=locked() || !state.connected;
    }
    function refresh() {
      const query=normalize(byId('projectSourceSearch').value), teams=state.teams.filter(t=>normalize(t.displayName).includes(query));
      byId('projectSourceCount').textContent=`${model.source?1:0} đã chọn · ${teams.length} Team`;
      byId('projectSourceList').innerHTML=state.connected?teams.map(t=>`<label class="team-select-row project-source-choice ${t.id===model.source?'active':''}"><input type="radio" name="project-source" value="${esc(t.id)}" ${t.id===model.source?'checked':''}><span><strong>${esc(t.displayName)}</strong><small>${esc(t.description||t.id)}</small></span><i class="fa-solid fa-chevron-right" aria-hidden="true"></i></label>`).join('')||'<div class="empty">Không tìm thấy Team mẫu.</div>':'<div class="empty">Kết nối để tải các Team bạn tham gia.</div>';
      update();
    }
    function renderChannels() {
      byId('projectChannelList').innerHTML=visibleChannels().map(c=>`<label class="channel-row"><input type="checkbox" data-channel="${esc(c.id)}" ${model.selected.has(c.id)?'checked':''}><span>${esc(c.displayName)}</span><small class="channel-kind">${esc(c.membershipType)}</small></label>`).join('')||'<div class="empty">Không có kênh phù hợp.</div>';update();
    }
    async function loadChannels() {
      if (locked()||!model.source||!state.connected) return;
      const request=++model.channelRequest, source=model.source;model.status='loading';model.channels=[];model.selected.clear();update();
      byId('projectChannelList').innerHTML='<div class="empty">Đang tải kênh…</div>';window.toolButtonBusy(byId('projectReloadChannels'),true);
      try { const data=await api(`/api/teams/${encodeURIComponent(source)}/channels`);if(request!==model.channelRequest||!model.active||!state.connected)return;model.channels=data.channels;model.status='ready';renderChannels(); }
      catch(error){if(request===model.channelRequest){model.status='error';byId('projectChannelList').innerHTML=`<div class="empty">${esc(error.message)}<br>Nhấn tải lại để thử lại.</div>`;}}
      finally {if(request===model.channelRequest){window.toolButtonBusy(byId('projectReloadChannels'),false);update();}}
    }
    function renderUsers() {
      byId('projectSelectedUsers').innerHTML=[...model.users.values()].map(u=>`<div class="chip project-person"><span><strong>${esc(u.displayName)}</strong><small>${esc(u.userPrincipalName||u.id)}</small></span><select data-role="${esc(u.id)}" aria-label="Quyền của ${esc(u.displayName)}"><option value="member" ${u.role==='member'?'selected':''}>Member</option><option value="owner" ${u.role==='owner'?'selected':''}>Owner</option></select><button type="button" class="icon-button" data-remove="${esc(u.id)}" aria-label="Bỏ chọn ${esc(u.displayName)}"><i class="fa-solid fa-xmark" aria-hidden="true"></i></button></div>`).join('')||'<div class="empty">Chưa chọn người dùng.</div>';
      byId('projectUserResults').querySelectorAll('[data-user]').forEach(b=>b.setAttribute('aria-pressed',String(model.users.has(b.dataset.user))));update();
    }
    const on=(id,event,fn)=>byId(id).addEventListener(event,fn);
    on('projectSourceSearch','input',refresh);
    on('projectSourceList','change',e=>{if(locked())return;model.source=e.target.value;byId('projectChannelFilter').value='all';refresh();loadChannels();});
    on('projectReloadChannels','click',loadChannels);
    on('projectChannelFilter','change',()=>{if(!locked())renderChannels();});
    on('projectChannelList','change',e=>{if(locked()||!e.target.dataset.channel)return;e.target.checked?model.selected.add(e.target.dataset.channel):model.selected.delete(e.target.dataset.channel);update();});
    on('projectSelectAllChannels','change',e=>{if(locked())return;visibleChannels().forEach(c=>e.target.checked?model.selected.add(c.id):model.selected.delete(c.id));renderChannels();});
    on('projectClearChannels','click',()=>{if(!locked()){model.selected.clear();renderChannels();}});
    on('projectClearSource','click',()=>{if(locked())return;model.channelRequest++;model.source='';model.channels=[];model.selected.clear();model.status='idle';byId('projectChannelList').innerHTML='<div class="empty">Chọn một Team để xem các kênh.</div>';refresh();});
    on('projectClearUsers','click',()=>{if(!locked()){model.users.clear();renderUsers();}});
    on('projectClearUserSearch','click',()=>{if(locked())return;byId('projectUserSearch').value='';byId('projectUserSearch').dispatchEvent(new Event('input'));});
    on('projectSelectedUsers','change',e=>{if(locked())return;const user=model.users.get(e.target.dataset.role);if(user){user.role=e.target.value;update();}});
    on('projectSelectedUsers','click',e=>{if(locked())return;const b=e.target.closest('[data-remove]');if(b){model.users.delete(b.dataset.remove);renderUsers();}});
    on('projectName','input',update);
    on('projectTreeMode','click',()=>{model.execution=!model.execution;tree();});
    on('projectUserSearch','input',()=>{
      const request=++model.searchRequest, query=byId('projectUserSearch').value;clearTimeout(model.timer);byId('projectSearchCount').textContent='';byId('projectUserResults').innerHTML='<div class="empty">Nhập ít nhất 2 chữ/số để tìm người dùng.</div>';update();
      if(locked()||!state.connected||normalize(query).length<2)return;
      model.timer=setTimeout(async()=>{
        byId('projectUserResults').innerHTML='<div class="empty">Đang tìm…</div>';
        try {const data=await api(`/api/users?q=${encodeURIComponent(query)}`);if(request!==model.searchRequest||!model.active||!state.connected)return;
          byId('projectSearchCount').textContent=`${data.users.length} kết quả`;byId('projectUserResults').replaceChildren();
          for(const user of data.users){const b=document.createElement('button');b.type='button';b.className='project-user-choice';b.dataset.user=user.id;b.setAttribute('aria-pressed',String(model.users.has(user.id)));b.innerHTML=`<span><strong>${esc(user.displayName)}</strong><small>${esc(user.userPrincipalName||user.id)}</small></span><i class="fa-solid fa-check" aria-hidden="true"></i>`;b.onclick=()=>{if(locked())return;if(model.users.has(user.id))model.users.delete(user.id);else if(model.users.size<100)model.users.set(user.id,{...user,role:'member'});else notify('Tối đa 100 người mỗi dự án.','warning');renderUsers();};byId('projectUserResults').append(b);}
          if(!data.users.length)byId('projectUserResults').innerHTML='<div class="empty">Không tìm thấy người phù hợp.</div>';
        }catch(error){if(request===model.searchRequest&&model.active)byId('projectUserResults').innerHTML=`<div class="empty">${esc(error.message)}</div>`;}
      },300);
    });
    function setLock(busy, button='projectCreate') {
      setBusy(busy);grid.querySelector('.project-selection-stack').inert=busy;
      for(const id of ['projectName','projectDescription','projectCopyTopFolders','projectResume'])byId(id).disabled=busy;
      window.toolButtonBusy(byId(button),busy);update();
    }
    function renderJob(job){model.job=job;tree();workflow();byId('projectProgress').textContent=job.status;byId('projectTrace').textContent=job.trace.map(t=>`[${t.time}] ${t.status}\n${t.command||''}\n${t.detail||''}`).join('\n\n');byId('projectTraceCount').textContent=`${job.trace.length} bước · ${job.done?'Đã kết thúc':'Đang thực hiện'}`;byId('projectViewTrace').disabled=!job.trace.length;byId('projectViewReport').hidden=!job.results.length;}
    const report=job=>{const rows=job.results.map(r=>({...r}));if(rows.length){rows[0].projectStructure=JSON.parse(JSON.stringify(job.structure));rows[0].trace=job.trace.map(t=>({...t}));}return rows;};
    async function follow(job){renderJob(job);while(!job.done){await new Promise(r=>setTimeout(r,Math.max(2000,job.waitMs||0)));job=await api('/api/projects/step',{method:'POST',body:JSON.stringify({requestId:model.requestId,cursor:job.cursor})});renderJob(job);}const rows=report(job), errors=rows.filter(r=>r.status==='Error').length;notify(`Dự án ${job.name}: ${rows.length} kết quả · ${errors} lỗi.`,errors?'warning':'success',rows);if(traceDialog.open)traceDialog.close();showResults(rows,true);}
    on('projectCreate','click',async()=>{
      if(locked()||byId('projectCreate').disabled)return;
      if(![...model.users.values()].some(u=>u.role==='owner')){notify('Chọn ít nhất một người dùng có quyền Owner trước khi tạo dự án.','error');byId('projectSelectedUsers').querySelector('select')?.focus();return;}
      const body={requestId:crypto.randomUUID(),sourceTeamId:model.source,channelIds:[...model.selected],users:[...model.users.values()].map(u=>({id:u.id,role:u.role})),displayName:byId('projectName').value.trim(),description:byId('projectDescription').value.trim(),copyTopFolders:byId('projectCopyTopFolders').checked,confirmed:true};
      state.confirming=true;setLock(true);
      try {const support=await api('/api/status');if(!support.projectCreation)throw new Error('Server chưa hỗ trợ tạo dự án. Khởi động lại bản mới.');
        const accepted=await askInAppModal({title:'Xác nhận tạo dự án Team',description:`Team mới: ${body.displayName}. ${body.description}`,warning:'Tạo Team riêng tư và các kênh theo mẫu. Quyền đã chọn áp dụng cho Team và kênh riêng/chia sẻ. Kênh mặc định luôn có. '+(body.copyTopFolders?'Tạo các folder cấp đầu tiên rỗng theo mẫu; không sao chép thư mục con hoặc file.':'Không sao chép thư mục hoặc file.')+' Không sao chép thành viên mẫu.',listLabel:`${body.channelIds.length} kênh · ${body.users.length} người`,items:[...model.users.values()].map(u=>({title:u.displayName,subtitle:u.userPrincipalName||u.id,badge:u.role==='owner'?'Owner':'Member'})).concat(selectedChannels().map(c=>({title:c.displayName,badge:c.membershipType}))),acceptText:'Tạo dự án',cancelText:'Quay lại kiểm tra'});
        if(!accepted)return;model.requestId=body.requestId;try{sessionStorage.setItem('teams-project-request',model.requestId);}catch(_){}state.confirming=false;update();byId('projectProgress').textContent='Đang kiểm tra mẫu và người dùng…';await follow(await api('/api/projects',{method:'POST',body:JSON.stringify(body)}));
      }catch(error){if(error.projectAccepted===false){model.requestId='';try{sessionStorage.removeItem('teams-project-request');}catch(_){}}byId('projectProgress').textContent=error.message+(model.requestId?' Dùng Tiếp tục theo dõi; kiểm tra Teams trước khi tạo lại.':'');notify(byId('projectProgress').textContent,'error');}
      finally{state.confirming=false;setLock(false);if(!model.requestId)byId('projectCreate').focus();}
    });
    on('projectResume','click',async()=>{if(locked()||!state.connected||!model.requestId)return;setLock(true,'projectResume');try{await follow(await api(`/api/projects/job?requestId=${encodeURIComponent(model.requestId)}`));}catch(e){byId('projectProgress').textContent=`Chưa xác định đầy đủ kết quả: ${e.message}`;notify(byId('projectProgress').textContent,'warning');}finally{setLock(false,'projectResume');}});
    on('projectReuse','click',()=>{
      if(locked() || !state.connected || !model.job?.done)return;
      model.requestId='';model.job=null;model.execution=false;
      try{sessionStorage.removeItem('teams-project-request');}catch(_){}
      byId('projectName').value='';byId('projectProgress').textContent='Giữ cấu hình đã chọn. Nhập tên dự án mới rồi xác nhận tạo.';
      byId('projectTrace').textContent='';byId('projectTraceCount').textContent='';
      byId('projectViewTrace').disabled=true;byId('projectViewReport').hidden=true;
      update();byId('projectName').focus();
    });
    on('projectViewReport','click',()=>{if(model.job?.results.length)showResults(report(model.job),true);});
    on('projectViewTrace','click',()=>{if(model.job?.trace.length)traceDialog.showModal();});
    const closeTrace=()=>{traceDialog.close();byId('projectViewTrace').focus();};on('projectTraceClose','click',closeTrace);on('projectTraceDone','click',closeTrace);traceDialog.addEventListener('cancel',e=>{e.preventDefault();closeTrace();});
    function hide(){model.active=false;grid.hidden=true;model.searchRequest++;clearTimeout(model.timer);if(model.status==='loading'){model.channelRequest++;model.status='idle';}byId('projectTaskButton').classList.remove('active');byId('projectTaskButton').setAttribute('aria-pressed','false');}
    function activate(push=true){if(locked())return;prepareTask();model.active=true;grid.hidden=false;document.querySelector('.work-grid').hidden=true;document.querySelector('.password-workspace').hidden=true;byId('projectSourcePanel').prepend(byId('panelTools'));for(const id of ['memberTaskButton','passwordTaskButton','projectTaskButton','restoreTaskButton']){byId(id).classList.toggle('active',id==='projectTaskButton');byId(id).setAttribute('aria-pressed',String(id==='projectTaskButton'));}if(push&&location.hash!=='#/create-project')history.pushState(null,'','#/create-project');refresh();renderUsers();if(model.source&&model.status==='idle')loadChannels();}
    on('projectTaskButton','click',()=>{closeTaskPanel();activate();});
    async function reset(){if(locked())return;if(model.requestId&&!model.job?.done){const accepted=await askInAppModal({title:'Bỏ theo dõi quy trình?',description:'Tài nguyên có thể đã được tạo. Kiểm tra Teams trước khi tạo lại.',warning:'Chỉ xóa lựa chọn và báo cáo hiện tại; không xóa Team trên Microsoft 365.',listLabel:'Quy trình',items:[{title:model.job?.name||'Dự án đang theo dõi'}],acceptText:'Làm lại',cancelText:'Giữ quy trình'});if(!accepted)return;}model.channelRequest++;model.searchRequest++;clearTimeout(model.timer);model.source='';model.channels=[];model.selected.clear();model.users.clear();model.status='idle';model.requestId='';model.job=null;model.execution=false;try{sessionStorage.removeItem('teams-project-request');}catch(_){}for(const id of ['projectName','projectDescription','projectSourceSearch','projectUserSearch'])byId(id).value='';byId('projectChannelFilter').value='all';byId('projectChannelList').innerHTML='<div class="empty">Chọn một Team để xem các kênh.</div>';byId('projectUserResults').innerHTML='<div class="empty">Nhập ít nhất 2 chữ/số để tìm người dùng.</div>';byId('projectProgress').textContent='';byId('projectTrace').textContent='';byId('projectSearchCount').textContent='';byId('projectViewTrace').disabled=true;byId('projectViewReport').hidden=true;refresh();renderUsers();notify('Đã làm lại tác vụ tạo dự án.','info');}
    refresh();renderUsers();
    return {refresh,hide,reset,isActive:()=>model.active,handleRoute(){if(locked()&&model.active){history.replaceState(null,'','#/create-project');return true;}if(location.hash==='#/create-project'){activate(false);return true;}return false;},disconnect(){model.channelRequest++;model.searchRequest++;clearTimeout(model.timer);model.source='';model.channels=[];model.selected.clear();model.users.clear();model.status='idle';byId('projectChannelList').innerHTML='<div class="empty">Kết nối để tải kênh.</div>';byId('projectUserResults').innerHTML='<div class="empty">Kết nối để tìm người dùng.</div>';refresh();renderUsers();}};
  };
})();
