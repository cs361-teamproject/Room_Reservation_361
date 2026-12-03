# Room Reservation & Utilization Management System

ระบบจองห้องเรียน/ห้องประชุม (CS361 Project) นักศึกษาและอาจารย์จองห้อง เจ้าหน้าที่อนุมัติ ผู้ใช้เช็กอินตอนเข้าใช้ห้อง

- เว็บ: https://main.d1y960msxzwtz9.amplifyapp.com
- API: `https://tx8a057t1i.execute-api.ap-southeast-1.amazonaws.com/dev/api` (เช็กสถานะได้ที่ `/health`)

## สถาปัตยกรรม

```
Browser ──▶ Amplify (React)
   │
   ├──▶ Cognito (login, ได้ ID token)
   │
   └──▶ API Gateway (ตรวจ token) ──▶ Lambda (1 resource = 1 function) ──▶ RDS PostgreSQL
                                          │                              (private subnet)
                                          └──▶ S3 รูปห้อง (ผ่าน VPC gateway endpoint ไม่มี NAT)
```

ทั้งหมดอยู่ที่ AWS **ap-southeast-1** และ RDS ปิดอัตโนมัติ 02:00–07:00 (EventBridge Scheduler)

| ส่วน | เทคโนโลยี |
|---|---|
| Frontend | React 19, Vite, TypeScript, Tailwind, AWS Amplify (Cognito) |
| Backend | Lambda (Node 22), Hono, Drizzle ORM, Zod |
| Database | PostgreSQL 17 (RDS) |
| Infra | Terraform (VPC, RDS, Cognito, S3, Scheduler) + AWS SAM (API Gateway, Lambda) |

## Role

| Role | ทำอะไรได้ |
|---|---|
| Student / Lecturer | จอง แก้เวลา ยกเลิก และเช็กอินการจองของตัวเอง |
| Staff | อนุมัติ/ไม่อนุมัติคำขอ (หน้าปฏิทิน) และจัดการห้อง |
| Admin | จัดการห้อง กติกาห้อง และดูสถิติ |

กติกาหลัก: จองทับเวลาไม่ได้ (DB constraint), เช็กอินได้ 15 นาทีก่อนถึง 15 นาทีหลังเวลาเริ่ม ไม่เช็กอินจะเป็น `NO_SHOW` และคืนห้อง

## โครงสร้าง

```
frontend/          React app
backend-lambda/    Lambda functions, schema และ migrations (ดู backend-lambda/README.md)
infra/terraform/   Terraform
docs/              เอกสารประกอบ
archive/           backend เวอร์ชันเก่า (NestJS) ไม่ได้ใช้แล้ว
```

## รันในเครื่อง

ต้องมี Node 22 และ Docker

```bash
# 1) Database + backend (http://localhost:3000/api)
docker compose up -d db
cd backend-lambda && cp .env.example .env && npm install
npm run db:migrate && npm run db:seed
npm run dev

# 2) Frontend (http://localhost:5173) อีก terminal
cd frontend && cp .env.example .env && npm install
npm run dev
```

## Deploy

- **Frontend:** merge เข้า `main` แล้ว Amplify build และ deploy ให้เอง
- **Infra:** `cd infra/terraform && terraform plan && terraform apply`
- **Backend:** build จาก `main` แล้วใช้ `sam deploy` (ใส่ parameter จาก output ของ Terraform) จากนั้นรัน migration:

```bash
cd backend-lambda && npm run build
sam deploy --template-file template.yaml --stack-name roomres-backend-dev \
  --region ap-southeast-1 --resolve-s3 --capabilities CAPABILITY_IAM \
  --parameter-overrides PrivateSubnetIds=... LambdaSecurityGroupId=... DatabaseUrl=... \
    AllowedOrigins=... S3BucketName=... S3PublicUrl=... CognitoUserPoolArn=...
aws lambda invoke --region ap-southeast-1 --function-name roomres-migrate-dev \
  --cli-binary-format raw-in-base64-out --payload '{}' out.json && cat out.json
```

> ห้ามใช้ `sam deploy --guided` เพราะจะเขียนรหัส DB ลงไฟล์ `samconfig.toml`
