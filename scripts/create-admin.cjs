const { PrismaClient } = require('@prisma/client');
const { PrismaPg } = require('@prisma/adapter-pg');
const { Pool } = require('pg');
const bcrypt = require('bcrypt');

async function main() {
  const email = (process.argv[2] || '').trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw new Error('Provide a valid admin email.');
  let password = '';
  for await (const chunk of process.stdin) password += chunk;
  password = password.replace(/\r?\n$/, '');
  if (password.length < 12 || Buffer.byteLength(password) > 72) {
    throw new Error('Use at least 12 characters and at most 72 UTF-8 bytes.');
  }
  const pool = new Pool({ connectionString: process.env.DATABASE_URL, max: 1 });
  const prisma = new PrismaClient({ adapter: new PrismaPg(pool) });
  try {
    if (await prisma.user.findUnique({ where: { email } })) {
      throw new Error('That email already exists; no account was modified.');
    }
    await prisma.user.create({
      data: { email, name: 'Store owner', role: 'SUPER_ADMIN', password: await bcrypt.hash(password, 12) },
    });
    console.log(`Created super admin: ${email}`);
  } finally {
    await prisma.$disconnect();
    await pool.end();
  }
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
