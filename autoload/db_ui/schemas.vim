function! s:strip_quotes(results) abort
  return split(substitute(join(a:results),'"','','g'))
endfunction

function! s:results_parser(results, delimiter, min_len) abort
  if a:min_len ==? 1
    return filter(a:results, '!empty(trim(v:val))')
  endif
  let mapped = map(a:results, {_,row -> filter(split(row, a:delimiter), '!empty(trim(v:val))')})
  if a:min_len > 1
    return filter(mapped, 'len(v:val) ==? '.a:min_len)
  endif

  let counts = map(copy(mapped), 'len(v:val)')
  let min_len = max(counts)

  return filter(mapped,'len(v:val) ==? '.min_len)
endfunction

let s:postgres_foreign_key_query = "
      \ SELECT ccu.table_name AS foreign_table_name, ccu.column_name AS foreign_column_name, ccu.table_schema as foreign_table_schema
      \ FROM
      \     information_schema.table_constraints AS tc
      \     JOIN information_schema.key_column_usage AS kcu
      \       ON tc.constraint_name = kcu.constraint_name
      \     JOIN information_schema.constraint_column_usage AS ccu
      \       ON ccu.constraint_name = tc.constraint_name
      \ WHERE constraint_type = 'FOREIGN KEY' and kcu.column_name = '{col_name}' LIMIT 1"

let s:postgres_list_schema_query = "
    \ SELECT nspname as schema_name
    \ FROM pg_catalog.pg_namespace
    \ WHERE nspname !~ '^pg_temp_'
    \   and pg_catalog.has_schema_privilege(current_user, nspname, 'USAGE')
    \   /*schema_filter:nspname*/
    \ order by nspname"

" `/*schema_filter:COLUMN*/` marks where the schema filter of a connection goes
" (see db_ui#schemas#with_filter). Left as it is, it is only a comment.
if empty(g:db_ui_use_postgres_views)
  let postgres_tables_and_views = "
        \ SELECT table_schema, table_name FROM information_schema.tables
        \ WHERE 1 = 1 /*schema_filter:table_schema*/ ;"
else
  let postgres_tables_and_views = "
        \ SELECT table_schema, table_name FROM information_schema.tables
        \ WHERE 1 = 1 /*schema_filter:table_schema*/ UNION ALL
        \ select schemaname, matviewname from pg_matviews
        \ WHERE 1 = 1 /*schema_filter:schemaname*/;"
endif
let s:postgres_tables_and_views = postgres_tables_and_views

let s:postgresql = {
      \ 'args': ['-A', '-c'],
      \ 'foreign_key_query': s:postgres_foreign_key_query,
      \ 'schemes_query': s:postgres_list_schema_query,
      \ 'schemes_tables_query': s:postgres_tables_and_views,
      \ 'select_foreign_key_query': 'select * from "%s"."%s" where "%s" = %s',
      \ 'cell_line_number': 2,
      \ 'cell_line_pattern': '^-\++-\+',
      \ 'parse_results': {results,min_len -> s:results_parser(filter(results, '!empty(v:val)')[1:-2], '|', min_len)},
      \ 'default_scheme': 'public',
      \ 'layout_flag': '\\x',
      \ 'quote': 1,
      \ }

let s:sqlserver_foreign_keys_query = "
      \ SELECT TOP 1 c2.table_name as foreign_table_name, kcu2.column_name as foreign_column_name, kcu2.table_schema as foreign_table_schema
      \ from   information_schema.table_constraints c
      \        inner join information_schema.key_column_usage kcu
      \          on c.constraint_schema = kcu.constraint_schema and c.constraint_name = kcu.constraint_name
      \        inner join information_schema.referential_constraints rc
      \          on c.constraint_schema = rc.constraint_schema and c.constraint_name = rc.constraint_name
      \        inner join information_schema.table_constraints c2
      \          on rc.unique_constraint_schema = c2.constraint_schema and rc.unique_constraint_name = c2.constraint_name
      \        inner join information_schema.key_column_usage kcu2
      \          on c2.constraint_schema = kcu2.constraint_schema and c2.constraint_name = kcu2.constraint_name and kcu.ordinal_position = kcu2.ordinal_position
      \ where  c.constraint_type = 'FOREIGN KEY'
      \ and kcu.column_name = '{col_name}'
      \ "

let s:sqlserver = {
      \   'args': ['-h-1', '-W', '-s', '|', '-Q'],
      \   'foreign_key_query': trim(s:sqlserver_foreign_keys_query),
      \   'schemes_query': 'SELECT schema_name FROM INFORMATION_SCHEMA.SCHEMATA',
      \   'schemes_tables_query': 'SELECT table_schema, table_name FROM INFORMATION_SCHEMA.TABLES',
      \   'select_foreign_key_query': 'select * from %s.%s where %s = %s',
      \   'cell_line_number': 2,
      \   'cell_line_pattern': '^-\+.-\+',
      \   'parse_results': {results, min_len -> s:results_parser(results[0:-3], '|', min_len)},
      \   'quote': 0,
      \   'default_scheme': 'dbo',
      \ }

let s:mysql_foreign_key_query =  "
      \ SELECT referenced_table_name, referenced_column_name, referenced_table_schema
      \ from information_schema.key_column_usage
      \ where referenced_table_name is not null and column_name = '{col_name}' LIMIT 1"
let s:mysql = {
      \ 'foreign_key_query': s:mysql_foreign_key_query,
      \ 'schemes_query': 'SELECT schema_name FROM information_schema.schemata',
      \ 'schemes_tables_query': 'SELECT table_schema, table_name FROM information_schema.tables',
      \ 'select_foreign_key_query': 'select * from %s.%s where %s = %s',
      \ 'cell_line_number': 3,
      \ 'requires_stdin': v:true,
      \ 'cell_line_pattern': '^+-\++-\+',
      \ 'parse_results': {results, min_len -> s:results_parser(results[1:], '\t', min_len)},
      \ 'default_scheme': '',
      \ 'layout_flag': '\\G',
      \ 'quote': 0,
      \ 'filetype': 'mysql',
      \ }

let s:oracle_args = join(
      \    [
           \  'SET linesize 4000',
           \  'SET pagesize 4000',
           \  'COLUMN owner FORMAT a20',
           \  'COLUMN table_name FORMAT a25',
           \  'COLUMN column_name FORMAT a25',
           \  '%s',
      \    ],
      \    ";\n"
      \ ).';'

function! s:get_oracle_queries()
  let common_condition = ""

  if !g:db_ui_is_oracle_legacy
    let common_condition = "AND U.common = 'NO'"
  endif

  let foreign_key_query = "
      \SELECT /*csv*/ DISTINCT RFRD.table_name, RFRD.column_name, RFRD.owner
      \ FROM all_cons_columns RFRD
      \ JOIN all_constraints CON ON RFRD.constraint_name = CON.r_constraint_name
      \ JOIN all_cons_columns RFRING ON CON.constraint_name = RFRING.constraint_name
      \ JOIN all_users U ON CON.owner = U.username
      \ WHERE CON.constraint_type = 'R'
      \ " . common_condition . "
      \ AND RFRING.column_name = '{col_name}'"

  let schemes_query = "
      \SELECT /*csv*/ username
      \ FROM all_users U
      \ WHERE 1 = 1 /*schema_filter:U.username*/
      \ " . common_condition . "
      \ ORDER BY username"

  " the filter goes into both halves of the UNION, so Oracle reads only the
  " wanted schemas instead of every table and view of the database
  let schemes_tables_query = "
      \SELECT /*csv*/ T.owner, T.table_name
      \ FROM (
      \ SELECT owner, table_name
      \ FROM all_tables
      \ WHERE 1 = 1 /*schema_filter:owner*/
      \ UNION SELECT owner, view_name AS \"table_name\"
      \ FROM all_views
      \ WHERE 1 = 1 /*schema_filter:owner*/
      \ ) T
      \ JOIN all_users U ON T.owner = U.username
      \ WHERE 1 = 1
      \ " . common_condition . "
      \ ORDER BY T.table_name"

  return {
      \ 'foreign_key_query': printf(s:oracle_args, foreign_key_query),
      \ 'schemes_query': printf(s:oracle_args, schemes_query),
      \ 'schemes_tables_query': printf(s:oracle_args, schemes_tables_query),
      \ }
endfunction

let oracle_queries = s:get_oracle_queries()

let s:oracle = {
      \   'callable': 'filter',
      \   'cell_line_number': 1,
      \   'cell_line_pattern': '^-\+\( \+-\+\)*',
      \   'default_scheme': '',
      \   'foreign_key_query': oracle_queries.foreign_key_query,
      \   'has_virtual_results': v:true,
      \   'parse_results': {results, min_len -> s:results_parser(results[3:], '\s\s\+', min_len)},
      \   'parse_virtual_results': {results, min_len -> s:results_parser(results[3:], '\s\s\+', min_len)},
      \   'requires_stdin': v:true,
      \   'quote': v:true,
      \   'schemes_query': oracle_queries.schemes_query,
      \   'schemes_tables_query': oracle_queries.schemes_tables_query,
      \   'select_foreign_key_query': printf(s:oracle_args, 'SELECT /*csv*/ * FROM "%s"."%s" WHERE "%s" = %s'),
      \   'filetype': 'plsql',
      \ }

if index(['sql', 'sqlcl'], get(g:, 'dbext_default_ORA_bin', '')) >= 0
  let s:oracle.parse_results = {results, min_len -> s:results_parser(s:strip_quotes(results[3:]), ',', min_len)}
  let s:oracle.parse_virtual_results = {results, min_len -> s:results_parser(s:strip_quotes(results[3:]), ',', min_len)}
endif

if !exists('g:db_adapter_bigquery_region')
  let g:db_adapter_bigquery_region = 'region-us'
endif

let s:bigquery_schemas_query = printf("
      \ SELECT schema_name FROM `%s`.INFORMATION_SCHEMA.SCHEMATA
      \ ", g:db_adapter_bigquery_region)

let s:bigquery_schema_tables_query = printf("
      \ SELECT table_schema, table_name
      \ FROM `%s`.INFORMATION_SCHEMA.TABLES
      \ ", g:db_adapter_bigquery_region)

let s:db_adapter_bigquery_max_results = 100000
let s:bigquery = {
      \ 'callable': 'filter',
      \ 'args': ['--format=csv', '--max_rows=' .. s:db_adapter_bigquery_max_results],
      \ 'schemes_query': s:bigquery_schemas_query,
      \ 'schemes_tables_query': s:bigquery_schema_tables_query,
      \ 'parse_results': {results, min_len -> s:results_parser(results[1:], ',', min_len)},
      \ 'layout_flag': '\\x',
      \ 'requires_stdin': v:true,
      \ }


let s:clickhouse_schemes_query = "
      \ SELECT name as schema_name
      \ FROM system.databases
      \ ORDER BY name"

let s:clickhouse_schemes_tables_query = "
      \ SELECT database AS table_schema, name AS table_name
      \ FROM system.tables
      \ ORDER BY table_name"

let s:clickhouse = {
      \ 'args': ['-q'],
      \ 'schemes_query': trim(s:clickhouse_schemes_query),
      \ 'schemes_tables_query': trim(s:clickhouse_schemes_tables_query),
      \ 'cell_line_number': 1,
      \ 'cell_line_pattern': '^.*$',
      \ 'parse_results': {results, min_len -> s:results_parser(results, '\t', min_len)},
      \ 'default_scheme': '',
      \ 'quote': 1,
      \ }

" Add ClickHouse to the schemas dictionary
let s:schemas = {
      \ 'postgres': s:postgresql,
      \ 'postgresql': s:postgresql,
      \ 'sqlserver': s:sqlserver,
      \ 'mysql': s:mysql,
      \ 'mariadb': s:mysql,
      \ 'oracle': s:oracle,
      \ 'bigquery': s:bigquery,
      \ 'clickhouse': s:clickhouse,
      \ }


if !exists('g:db_adapter_postgres')
  let g:db_adapter_postgres = 'db#adapter#postgresql#'
endif

if !exists('g:db_adapter_sqlite3')
  let g:db_adapter_sqlite3 = 'db#adapter#sqlite#'
endif

function! db_ui#schemas#get(scheme) abort
  return get(s:schemas, a:scheme, {})
endfunction

function! s:format_query(db, scheme, query) abort
  let conn = type(a:db) == v:t_string ? a:db : a:db.conn
  let callable = get(a:scheme, 'callable', 'interactive')
  let cmd = db#adapter#dispatch(conn, callable) + get(a:scheme, 'args', [])
  if get(a:scheme, 'requires_stdin', v:false)
    return [cmd, a:query]
  endif
  return [cmd + [a:query], '']
endfunction

function! db_ui#schemas#query(db, scheme, query) abort
  let result = call('db#systemlist', s:format_query(a:db, a:scheme, a:query))
  return map(result, {_, val -> substitute(val, "\r$", "", "")})
endfunction

function! s:quote_literal(value) abort
  return "'" . substitute(a:value, "'", "''", 'g') . "'"
endfunction

" Put the schema filter of a connection into a query: every
" `/*schema_filter:COLUMN*/` becomes `AND COLUMN IN ('A', 'B')`. Without a
" filter the markers stay (they are comments). Queries without markers are
" returned as they are; the drawer filters their result instead.
function! db_ui#schemas#with_filter(query, schemas) abort
  if empty(a:schemas)
    return a:query
  endif
  let values = join(map(copy(a:schemas), {_, s -> s:quote_literal(s)}), ', ')
  return substitute(a:query, '/\*schema_filter:\([^*]\+\)\*/', '\=" AND " . submatch(1) . " IN (" . values . ")"', 'g')
endfunction

function! s:collect_output(state, job_id, data, event) dict abort
  let a:state.lines[-1] .= a:data[0]
  call extend(a:state.lines, a:data[1:])
endfunction

function! s:job_exited(state, job_id, status, event) dict abort
  let a:state.status = a:status
  let a:state.done = 1
endfunction

" Run several queries of one connection at the same time and return their
" results in the same order (each like db_ui#schemas#query). Every query starts
" its own client process; for clients with a slow start (SQLcl, a JVM) running
" them side by side instead of one after the other saves most of the time.
" Neovim only; Vim runs them one after the other.
" Optional 4th argument: { 'on_wait': Funcref }, called about once a second
" while the queries run, with the seconds waited so far (progress messages).
function! db_ui#schemas#query_all(db, scheme, queries, ...) abort
  let On_wait = get(get(a:, 1, {}), 'on_wait', v:null)
  if !has('nvim') || len(a:queries) < 2
    return map(copy(a:queries), {_, q -> db_ui#schemas#query(a:db, a:scheme, q)})
  endif

  let states = []
  try
    for query in a:queries
      let [cmd, input] = s:format_query(a:db, a:scheme, query)
      let cmd = copy(cmd)
      let env = {}
      " same handling of an `env VAR=value cmd` prefix as vim-dadbod
      if get(cmd, 0, '') ==# 'env'
        call remove(cmd, 0)
        while get(cmd, 0, '') =~# '^\w\+='
          let env[matchstr(cmd[0], '^\w\+')] = matchstr(cmd[0], '=\zs.*')
          call remove(cmd, 0)
        endwhile
      endif
      let state = { 'lines': [''], 'status': -1, 'done': 0, 'job': 0 }
      let state.job = jobstart(cmd, {
            \ 'env': env,
            \ 'on_stdout': function('s:collect_output', [state]),
            \ 'on_stderr': function('s:collect_output', [state]),
            \ 'on_exit': function('s:job_exited', [state]),
            \ })
      if state.job <= 0
        throw 'DB: could not start ' . get(cmd, 0, '')
      endif
      if !empty(input)
        call chansend(state.job, split(input, "\n", 1))
      endif
      call chanclose(state.job, 'stdin')
      call add(states, state)
    endfor

    " wait in small steps, like vim-dadbod, so <C-c> can still interrupt
    let started = reltime()
    let reported = 0
    while !empty(filter(copy(states), '!v:val.done'))
      sleep 1m
      let waited = float2nr(reltimefloat(reltime(started)))
      if waited > reported && type(On_wait) == v:t_func
        let reported = waited
        call On_wait(waited)
      endif
    endwhile
    let finished = 1
  finally
    if !exists('finished')
      for state in states
        if state.job > 0
          silent! call jobstop(state.job)
        endif
      endfor
    endif
  endtry

  let results = []
  for state in states
    let lines = state.lines
    if !empty(lines) && empty(lines[-1])
      call remove(lines, -1)
    endif
    let lines = state.status ? [] : lines
    call add(results, map(lines, {_, val -> substitute(val, "\r$", "", "")}))
  endfor
  return results
endfunction

function db_ui#schemas#supports_schemes(scheme, parsed_url)
  let schema_support = !empty(get(a:scheme, 'schemes_query', 0))
  if empty(schema_support)
    return 0
  endif
  let scheme_name = tolower(get(a:parsed_url, 'scheme', ''))
  " Mysql and MariaDB should not show schemas if the path (database name) is
  " defined
  if (scheme_name ==? 'mysql' || scheme_name ==? 'mariadb') && a:parsed_url.path !=? '/'
    return 0
  endif

  return 1
endfunction
