import os, sys, sqlite3, tempfile, hashlib, zlib, time, fcntl
from pathlib import Path
from contextlib import closing
os.umask(0o077)
home=Path.home().resolve()
root=Path(__file__).resolve().parent
lock=open(root/'lock','w')
fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
db=sqlite3.connect(root/'archive.sqlite')
db.executescript("""
CREATE TABLE IF NOT EXISTS blocks(id BLOB PRIMARY KEY,data BLOB);
CREATE TABLE IF NOT EXISTS versions(path TEXT,stamp INTEGER,seen INTEGER,ids BLOB,PRIMARY KEY(path,stamp));
""")
if len(sys.argv)>1:
    # Restore a single file to a new destination, optionally as of a Unix timestamp.
    path,dest=sys.argv[1:3]
    stamp=int(sys.argv[3]) if len(sys.argv)>3 else int(time.time())
    row=db.execute('SELECT ids FROM versions WHERE path=? AND stamp<=? ORDER BY stamp DESC LIMIT 1',(path,stamp)).fetchone()
    if not row: sys.exit('No matching snapshot')
    with open(dest,'xb') as out:
        for i in range(0,len(row[0]),32):
            key=row[0][i:i+32]
            data=zlib.decompress(db.execute('SELECT data FROM blocks WHERE id=?',(key,)).fetchone()[0])
            if hashlib.sha256(data).digest()!=key: raise ValueError('Damaged block')
            out.write(data)
    sys.exit()
patterns=[
'.claude/projects/**/*.jsonl','.claude/history.jsonl','.gemini/tmp/*/chats/*.json*',
'.cursor/projects/*/agent-transcripts/**/*.json*','.copilot/session-state/*/events.jsonl',
'.local/share/opencode/opencode.db',

'.t3*/userdata/statev2.sqlite','Library/Application Support/*/User/workspaceStorage/*/chatSessions/*.json*']
for base in ['.gemini/antigravity-cli','.t3*/userdata/providers/antigravity/*/antigravity-acp']:
    patterns.extend(base+'/'+s for s in ['conversations/*.db','conversation_summaries.db'])
for base in ['.codex','.codex_secondary']:
    patterns.extend(base+'/'+s for s in ['history.jsonl','sessions/**/*.jsonl','archived_sessions/**/*.jsonl','session_index.jsonl'])
patterns.append('Library/Application Support/Cursor/User/globalStorage/state.vscdb')
now=int(time.time())
errors=0
def save(p):
    name=str(p.relative_to(home))
    if p.suffix=='.vscdb' and not Path(str(p)+'-wal').exists():
        last=db.execute('SELECT stamp FROM versions WHERE path=? ORDER BY stamp DESC LIMIT 1',(name+'-chat.sqlite',)).fetchone()
        if last and p.stat().st_mtime < last[0]:
            db.execute('UPDATE versions SET seen=? WHERE path=? AND stamp=?',(now,name+'-chat.sqlite',last[0]))
            return
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        src=p
        if p.suffix in ('.sqlite','.db','.vscdb'):
            src=Path(tmp)/'copy'
            uri=p.as_uri()+'?mode=ro'
            try:
                a=sqlite3.connect(uri,uri=True)
                a.execute('SELECT count(*) FROM sqlite_master').fetchone()
            except sqlite3.OperationalError:
                # A closed WAL database may have no shared-memory file.
                import subprocess
                clone=Path(tmp)/'closed'
                before=p.stat().st_mtime_ns
                subprocess.run(['/bin/cp','-c',str(p),str(clone)],check=True)
                if any(Path(str(p)+suffix).exists() for suffix in ('-wal','-journal')) or p.stat().st_mtime_ns!=before:
                    raise
                a=sqlite3.connect(clone)
            with closing(a),closing(sqlite3.connect(src)) as b:
                a.execute("BEGIN")
                if p.suffix=='.vscdb':
                    name+='-chat.sqlite'
                    b.execute('CREATE TABLE cursorDiskKV(key TEXT PRIMARY KEY,value)')
                    with b:
                        rows=a.execute("""SELECT key,value FROM cursorDiskKV NOT INDEXED
                            WHERE key GLOB 'composerData:*' OR key GLOB 'bubbleId:*'
                            OR key GLOB 'composerConvHeaders:*' OR key GLOB 'agentKv:*'""")
                        b.executemany('INSERT INTO cursorDiskKV VALUES(?,?)',rows)
                else:
                    a.backup(b,pages=2048)
        keys=[]
        with src.open('rb') as f:
            for data in iter(lambda:f.read(262144),b''):
                key=hashlib.sha256(data).digest()
                if not db.execute('SELECT 1 FROM blocks WHERE id=?',(key,)).fetchone():
                    db.execute('INSERT INTO blocks VALUES(?,?)',(key,zlib.compress(data,1)))
                keys.append(key)
        ids=b''.join(keys)
        last=db.execute('SELECT stamp,ids FROM versions WHERE path=? ORDER BY stamp DESC LIMIT 1',(name,)).fetchone()
        if last and last[1]==ids:
            db.execute('UPDATE versions SET seen=? WHERE path=? AND stamp=?',(now,name,last[0]))
        else:
            db.execute('INSERT INTO versions VALUES(?,?,?,?)',(name,now,now,ids))
for pattern in patterns:
    for p in home.glob(pattern):
        if not p.is_file() or p.resolve()!=p: continue
        try:
            with db: save(p)
        except Exception as e:
            print(p,e,flush=True)
            errors+=1
    print(pattern,db.execute('SELECT count(*) FROM versions').fetchone()[0],flush=True)
if errors: sys.exit(1)
with db:
    if db.execute('DELETE FROM versions WHERE seen<?',(now-190*86400,)).rowcount:
        live={ids[i:i+32] for ids, in db.execute('SELECT ids FROM versions') for i in range(0,len(ids),32)}
        dead=[(k,) for k, in db.execute('SELECT id FROM blocks') if k not in live]
        db.executemany('DELETE FROM blocks WHERE id=?',dead)
print('Completed',time.ctime(),flush=True)
