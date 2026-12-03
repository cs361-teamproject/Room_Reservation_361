#!/usr/bin/env bash
# Trust-boundary test for the deployed stack: each step crosses one boundary and shows that
# the bad request stops there (and the good one goes through).
#
#   bash loadtest/boundary-test.sh            uses loadtest/users.prod.txt for passwords
#
# Needs only curl + python3 (no AWS credentials). Creates real bookings on a random far-future
# date and cancels them at the end, so the slots are freed again (rows stay as CANCELLED).
set -uo pipefail

API="${API:-https://tx8a057t1i.execute-api.ap-southeast-1.amazonaws.com/dev/api}"
REGION="${REGION:-ap-southeast-1}"
CLIENT_ID="${CLIENT_ID:-25l008tmddljjbdvf1v45k6gm1}"   # roomres-loadtest client (USER_PASSWORD_AUTH)
RDS_HOST="${RDS_HOST:-room-reservation-db-restored.ch68ugkcy2jv.ap-southeast-1.rds.amazonaws.com}"
USERS_FILE="${USERS_FILE:-$(dirname "$0")/users.prod.txt}"
STUDENT_A=6709900001
STUDENT_B=6709900002
ROOM_NORMAL=c6665ff6-b414-4b8a-becc-b23e2a28453b       # STUDENT+LECTURER, max 2 h, 39 seats
ROOM_LECTURER=9bfbce27-5215-440b-a40f-1b96143e858f     # LECTURER only

B=$'\e[1m'; G=$'\e[32m'; R=$'\e[31m'; D=$'\e[2m'; N=$'\e[0m'
PASS=0; FAIL=0
CREATED=()

password_of() { grep -E "^$1:" "$USERS_FILE" | head -1 | cut -d: -f2- | tr -d '\r'; }

# --- HTTP helpers: set CODE and BODY ----------------------------------------------------------
cognito_login() { # user password
  BODY=$(curl -s -w '\n%{http_code}' -X POST "https://cognito-idp.$REGION.amazonaws.com/" \
    -H 'Content-Type: application/x-amz-json-1.1' \
    -H 'X-Amz-Target: AWSCognitoIdentityProviderService.InitiateAuth' \
    -d "{\"AuthFlow\":\"USER_PASSWORD_AUTH\",\"ClientId\":\"$CLIENT_ID\",\"AuthParameters\":{\"USERNAME\":\"$1\",\"PASSWORD\":\"$2\"}}")
  CODE=${BODY##*$'\n'}; BODY=${BODY%$'\n'*}
}
api() { # METHOD PATH TOKEN [JSON]
  local args=(-s -w '\n%{http_code}' -X "$1" "$API$2")
  [ -n "$3" ] && args+=(-H "Authorization: $3")
  [ -n "${4:-}" ] && args+=(-H 'Content-Type: application/json' -d "$4")
  BODY=$(curl "${args[@]}"); CODE=${BODY##*$'\n'}; BODY=${BODY%$'\n'*}
}
json() { python3 -c "import sys,json
try: d=json.loads(sys.argv[1])
except Exception: print(''); sys.exit()
for k in sys.argv[2].split('.'):
  d=d.get(k) if isinstance(d,dict) else None
print('' if d is None else (json.dumps(d,ensure_ascii=False) if isinstance(d,(list,dict)) else d))" "$1" "$2"; }
short() { echo "$1" | tr -d '\n' | cut -c1-150; }

check() { # label expected-code
  if [ "$CODE" = "$2" ]; then PASS=$((PASS+1)); echo "  ${G}✓${N} $1 → ${B}$CODE${N}  ${D}$(short "$BODY")${N}"
  else FAIL=$((FAIL+1)); echo "  ${R}✗${N} $1 → ${B}$CODE${N} (expected $2)  $(short "$BODY")"; fi
}
section() { echo; echo "${B}$1${N}"; echo "  ${D}$2${N}"; }

# --- setup -----------------------------------------------------------------------------------
[ -f "$USERS_FILE" ] || { echo "Missing $USERS_FILE (username:password per line)"; exit 1; }
# A random weekday 200-400 days out, 10:00 Bangkok time, so runs don't collide with real bookings
read -r DAY < <(python3 -c "import random,datetime as t;d=t.date.today()+t.timedelta(days=random.randint(200,400))
while d.weekday()>4: d+=t.timedelta(days=1)
print(d)")
at() { echo "${DAY}T$1:00+07:00"; }

echo "${B}API :${N} $API"
echo "${B}Cognito :${N} cognito-idp.$REGION.amazonaws.com (client $CLIENT_ID)"
echo "${B}Test date :${N} $DAY"

# --- 1. Internet → Cognito -------------------------------------------------------------------
section "1) Internet → Cognito" "ส่ง username/password ไปขอ token (Bearer) จาก Cognito"
cognito_login "$STUDENT_A" "WrongPassword-123!"
BODY=$(json "$BODY" message); check "รหัสผิด: ไม่ได้ token" 400
cognito_login "nobody-$RANDOM" "WrongPassword-123!"
BODY=$(json "$BODY" message); check "ไม่มี user นี้: ไม่ได้ token" 400
cognito_login "$STUDENT_A" "$(password_of $STUDENT_A)"
TOKEN_A=$(json "$BODY" AuthenticationResult.IdToken); BODY="ได้ IdToken (JWT ${#TOKEN_A} ตัวอักษร)"
check "รหัสถูก ($STUDENT_A, STUDENT)" 200
cognito_login "$STUDENT_B" "$(password_of $STUDENT_B)"; TOKEN_B=$(json "$BODY" AuthenticationResult.IdToken)
[ -n "$TOKEN_A" ] && [ -n "$TOKEN_B" ] || { echo "${R}login failed, stop${N}"; exit 1; }

# --- 2. Internet → API Gateway ---------------------------------------------------------------
section "2) Internet → API Gateway" "Cognito authorizer ตรวจ token ก่อน ถ้าไม่ผ่านจะไม่ถึง Lambda: ไม่มี/ผิดรูปแบบ → 401, ลายเซ็นไม่ตรง → 403 (body เป็นของ API Gateway: {\"message\":...})"
api GET /bookings/mine ""
check "ไม่มี token" 401
api GET /bookings/mine "not-a-jwt"
check "token มั่ว" 401
TAMPERED="${TOKEN_A%?????}AAAAA"   # change the signature: header/payload intact, signature wrong
api GET /bookings/mine "$TAMPERED"
check "token ถูกแก้ลายเซ็น (signature ไม่ตรง)" 403
api GET /bookings/mine "$TOKEN_A"
BODY="$(json "$BODY" message)"; check "token ถูกต้อง: ผ่านถึง Lambda" 200

# --- 3. API Gateway → Lambda (business rules, checked again on the server) -------------------
section "3) API Gateway → Lambda" "Lambda ตรวจ role และกติกาห้องซ้ำทุกครั้ง ไม่เชื่อสิ่งที่ client ส่งมา"
api GET /bookings/manage "$TOKEN_A"
BODY="$(json "$BODY" message)"; check "STUDENT เปิดหน้าจัดการการจอง (STAFF/ADMIN เท่านั้น)" 403
api POST /bookings "$TOKEN_A" "{\"room_id\":\"$ROOM_LECTURER\",\"start_time\":\"$(at 10:00)\",\"end_time\":\"$(at 11:00)\",\"attendee_count\":5}"
BODY="$(json "$BODY" message)"; check "STUDENT จองห้องที่ allowed_roles = LECTURER" 403
api POST /bookings "$TOKEN_A" "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"$(at 10:00)\",\"end_time\":\"$(at 13:00)\",\"attendee_count\":5}"
BODY="$(json "$BODY" message) $(json "$BODY" data)"; check "จอง 3 ชม. ในห้องที่ max_hours = 2" 400
api POST /bookings "$TOKEN_A" "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"$(at 10:00)\",\"end_time\":\"$(at 11:00)\",\"attendee_count\":500}"
BODY="$(json "$BODY" message) $(json "$BODY" data)"; check "ผู้เข้าร่วม 500 คน เกินความจุห้อง 39 ที่นั่ง" 400
api POST /bookings "$TOKEN_A" "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"2020-01-01T10:00:00+07:00\",\"end_time\":\"2020-01-01T11:00:00+07:00\",\"attendee_count\":5}"
BODY="$(json "$BODY" message) $(json "$BODY" data)"; check "จองเวลาย้อนหลัง" 400

# --- 4. Lambda → RDS (DB constraint against overlapping bookings) ----------------------------
section "4) Lambda → RDS" "constraint booking_no_overlap ใน PostgreSQL กันเวลาทับซ้อน (SQLSTATE 23P01 → 409)"
api POST /bookings "$TOKEN_A" "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"$(at 10:00)\",\"end_time\":\"$(at 12:00)\",\"title\":\"boundary test\",\"attendee_count\":5}"
ID=$(json "$BODY" data.id); [ -n "$ID" ] && CREATED+=("$TOKEN_A $ID")
BODY="$(json "$BODY" message) status=$(json "$BODY" data.status)"; check "$STUDENT_A จอง 10:00-12:00 (ช่องว่าง)" 201
api POST /bookings "$TOKEN_B" "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"$(at 11:00)\",\"end_time\":\"$(at 12:00)\",\"attendee_count\":5}"
ID=$(json "$BODY" data.id); [ -n "$ID" ] && CREATED+=("$TOKEN_B $ID")
BODY="$(json "$BODY" message)"; check "$STUDENT_B จอง 11:00-12:00 ทับคนแรก" 409

echo "  ${D}ยิงพร้อมกัน 2 request ช่องเวลาเดียวกัน (race): ต้องได้ 201 หนึ่งตัว และ 409 หนึ่งตัว${N}"
RACE=$(mktemp -d)
for who in A B; do
  tok=TOKEN_$who
  curl -s -o "$RACE/$who.json" -w '%{http_code}' -X POST "$API/bookings" -H "Authorization: ${!tok}" \
    -H 'Content-Type: application/json' \
    -d "{\"room_id\":\"$ROOM_NORMAL\",\"start_time\":\"$(at 14:00)\",\"end_time\":\"$(at 15:00)\",\"attendee_count\":5}" > "$RACE/$who.code" &
done
wait
for who in A B; do
  tok=TOKEN_$who; id=$(json "$(cat "$RACE/$who.json")" data.id); [ -n "$id" ] && CREATED+=("${!tok} $id")
done
CODE="$(sort <(cat "$RACE/A.code") <(cat "$RACE/B.code") | tr '\n' ' ' | sed 's/ $//')"
BODY="A=$(cat "$RACE/A.code") B=$(cat "$RACE/B.code")"; check "race 14:00-15:00" "201 409"
rm -rf "$RACE"

echo "  ${D}RDS ไม่เปิดให้ internet เข้าตรงๆ (private subnet, SG รับเฉพาะ Lambda SG)${N}"
IP=$(getent hosts "$RDS_HOST" | awk '{print $1}')
if timeout 5 bash -c "</dev/tcp/$RDS_HOST/5432" 2>/dev/null; then CODE=open; else CODE=blocked; fi
BODY="$RDS_HOST → $IP (private IP)"; check "ต่อ PostgreSQL 5432 จากเครื่องนี้" blocked

# --- cleanup ---------------------------------------------------------------------------------
echo; echo "${D}cleanup: ยกเลิกการจองที่สร้างจาก test (${#CREATED[@]} รายการ)${N}"
for pair in "${CREATED[@]}"; do
  read -r tok id <<<"$pair"
  api POST "/bookings/$id/cancel" "$tok" '{"reason":"boundary test cleanup"}'
  echo "  ${D}cancel $id → $CODE${N}"
done

echo; echo "${B}Result: ${G}$PASS passed${N}${B}, $( [ $FAIL -eq 0 ] && echo "0 failed" || echo "${R}$FAIL failed${N}")${N}"
[ $FAIL -eq 0 ]
