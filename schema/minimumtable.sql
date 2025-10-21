-- 이 프로젝트 스코프(일정 입력 → 가격 엔진 → 추천 캐싱/공유)라면 **Next.js(App Router) + Supabase(Postgres + Auth + RLS + Edge Functions + Storage)**로 깔끔하게 갑니다. 성능/운영 부담도 낮고, Vercel 연동도 매끄럽습니다.

-- 서버( Supabase ) 선택 가이드

-- 언제 충분한가

-- CRUD 위주(일정·구간·로그 저장), 읽기 강한 페이지(결과 공유), 간헐적 계산(서버 액션/Edge Function) → ✔️ 충분

-- 쿼리 복잡도: 조인 2~3단, 집계/뷰 정도 → ✔️

-- 동시 사용자 중형(수천~수만/월) + 캐시 전략 → ✔️

-- 보완 포인트

-- 긴 연산(대규모 경로 탐색, 하루 수십만 회 시뮬): Edge Function 타임아웃/콜드스타트 고려 → 배치/큐(Upstash QStash) 또는 별도 워커.

-- 스케줄러: Supabase Cron(Edge Functions)로 일별 가격 테이블 리프레시.

-- 그래프 탐색: 지금은 DP/그리디라 OK. 다익스트라 필요 시 런타임에서 계산하고 결과만 캐싱.

-- 유저/권한: Supabase Auth 사용 (users 테이블은 auth.users 뷰로 접근)
create table itineraries (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id),
  title text,
  clazz text check (clazz in ('1st','2nd')) default '2nd',
  created_at timestamptz default now()
);

create table itinerary_days (
  id uuid primary key default gen_random_uuid(),
  itin_id uuid not null references itineraries(id) on delete cascade,
  day_index int not null,
  date date not null,
  "in" text not null,
  "out" text not null,
  activities jsonb not null default '[]' -- [{attractionId,label}]
);

create table recommendations (
  id uuid primary key default gen_random_uuid(),
  itin_id uuid not null references itineraries(id) on delete cascade,
  result jsonb not null,                 -- RecommendResponse
  algo_version text not null,
  created_at timestamptz default now()
);

create table price_snapshots (
  id uuid primary key default gen_random_uuid(),
  source text not null,                  -- 'stp','saver','jungfrau_vip'
  payload jsonb not null,                -- 원천/변환 데이터
  valid_from date not null,
  valid_to date,
  created_at timestamptz default now()
);
