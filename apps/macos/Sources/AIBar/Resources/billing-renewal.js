// Read-only billing metadata. No payment actions, guessed API endpoints or usage reset dates.
(() => {
  const MONTHS = {
    jan: 0, january: 0, feb: 1, february: 1, mar: 2, march: 2, apr: 3, april: 3,
    may: 4, jun: 5, june: 5, jul: 6, july: 6, aug: 7, august: 7,
    sep: 8, sept: 8, september: 8, oct: 9, october: 9, nov: 10, november: 10, dec: 11, december: 11,
  };
  function parseExplicitDate(raw) {
    const clean = raw.replace(/(\d)(st|nd|rd|th)\b/gi, '$1').replace(/,/g, '').trim();
    let y, m, d;
    if (/^\d{4}-\d{2}-\d{2}$/.test(clean)) {
      const parts = clean.split('-').map(Number);
      y = parts[0]; m = parts[1] - 1; d = parts[2];
    } else {
      const mdy = clean.match(/^([A-Za-z]+)\s+(\d{1,2})\s+(\d{4})$/);
      const dmy = !mdy && clean.match(/^(\d{1,2})\s+([A-Za-z]+)\s+(\d{4})$/);
      if (mdy) { m = MONTHS[mdy[1].toLowerCase()]; d = Number(mdy[2]); y = Number(mdy[3]); }
      else if (dmy) { d = Number(dmy[1]); m = MONTHS[dmy[2].toLowerCase()]; y = Number(dmy[3]); }
      else return null;
    }
    if (m === undefined || !Number.isInteger(y) || !Number.isInteger(d)) return null;
    const date = new Date(y, m, d);
    return date.getFullYear() === y && date.getMonth() === m && date.getDate() === d ? date : null;
  }
  function extract(text,now=new Date()) {
    const lines=String(text||'').split(/\n/).map(s=>s.trim()).filter(Boolean);
    const label=/(?:next\s+(?:billing|payment|renewal)(?:\s+date)?|(?:subscription|plan)\s+(?:(?:will\s+)?automatically\s+|will\s+)?renews?(?:\s+on)?|renews?\s+on|renewal\s+date)/i;
    const canceled=/\b(?:cancelled|canceled|will not renew|does not renew|auto[- ]renewal (?:is )?off)\b/i;
    const today=new Date(now.getFullYear(),now.getMonth(),now.getDate());
    const month=/(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)/.source;
    const datePattern=new RegExp(`\\b(\\d{4}-\\d{2}-\\d{2}|${month}\\s+\\d{1,2}(?:st|nd|rd|th)?[,]?\\s+\\d{4}|\\d{1,2}(?:st|nd|rd|th)?\\s+${month}[,]?\\s+\\d{4})\\b`,'i');
    for(let i=0;i<lines.length;i++) {
      if(!label.test(lines[i]))continue;
      const context=lines.slice(Math.max(0,i-1),i+3).join(' ');
      if(canceled.test(context))continue;
      const tail=lines.slice(i,i+3).join(' ').replace(/^.*?(?:next\s+(?:billing|payment|renewal)(?:\s+date)?|(?:subscription|plan)\s+(?:(?:will\s+)?automatically\s+|will\s+)?renews?(?:\s+on)?|renews?\s+on|renewal\s+date)/i,'').slice(0,90);
      const match=tail.match(datePattern);
      if(!match||/\b(?:invoice|credits?|reset|expires)\b/i.test(tail.slice(0,match.index)))continue;
      const date=parseExplicitDate(match[1]);
      if(!date||!Number.isFinite(date.getTime())||date<today)continue;
      return `${date.getFullYear()}-${String(date.getMonth()+1).padStart(2,'0')}-${String(date.getDate()).padStart(2,'0')}`;
    }
    return null;
  }
  globalThis.PulsarBilling={extract};
})();
