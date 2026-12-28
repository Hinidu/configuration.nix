const { mkdtemp } = require('node:fs/promises')
const { tmpdir } = require('node:os')
const { join } = require('node:path')
const { createInterface } = require('node:readline')

const [driver, executablePath, profile, startUrl] = process.argv.slice(2)
const { chromium } = require(driver)

async function open(page, url) {
  if (!/^https?:\/\//.test(url)) throw Error('Expected an HTTP(S) URL')
  await page.goto(url, { waitUntil: 'domcontentloaded' })
}

async function run(context) {
  let page = context.pages()[0]
  if (startUrl) await open(page, startUrl)
  // Dispose readline on quit or error even if the terminal is still open.
  using input = createInterface({ input: process.stdin, terminal: false })
  if (process.stdin.isTTY) console.log('Ready')
  for await (const line of input) {
    const command = line.trim()
    if (!command) continue
    if (command === 'quit') break
    const [verb] = command.split(/\s/, 1)
    const argument = command.slice(verb.length).trim()
    switch (verb) {
      case 'open':
        await open(page, argument)
        break
      case 'snapshot':
        console.log(await page.locator(argument || 'body').ariaSnapshot())
        break
      case 'screenshot': {
        const directory = await mkdtemp(join(tmpdir(), 'agents-browser-'))
        const path = join(directory, 'page.png')
        const target = argument ? page.locator(argument) : page
        await target.screenshot({ path })
        console.log(path)
        break
      }
      case 'click':
      case 'wait':
        if (!argument) throw Error(`${verb} requires a selector`)
        if (verb === 'click') await page.locator(argument).click()
        else await page.locator(argument).waitFor()
        break
      case 'fill': {
        const pair = JSON.parse(argument)
        if (!Array.isArray(pair) || pair.length !== 2 ||
            !pair.every(part => typeof part === 'string')) {
          throw Error('Expected fill ["selector","text"]')
        }
        const [selector, text] = pair
        await page.locator(selector).fill(text)
        break
      }
      case 'press':
        await page.keyboard.press(argument)
        break
      case 'eval':
        console.log(JSON.stringify(await page.evaluate(argument)))
        break
      case 'tabs':
        for (const [index, tab] of context.pages().entries()) {
          console.log(index + 1, tab === page ? '*' : '-', await tab.title())
        }
        break
      case 'tab': {
        const target = context.pages()[Number(argument) - 1]
        if (!target) throw Error(`No such tab ${argument}`)
        page = target
        await page.bringToFront()
        break
      }
      default:
        throw Error(`Unknown command: ${verb}. See agents-browser --help.`)
    }
    if (process.stdin.isTTY) console.log('Ready')
  }
}

async function main() {
  const context = await chromium.launchPersistentContext(profile, {
    executablePath,
    headless: true,
    chromiumSandbox: true,
    // Match manual Chrome's password store so it can decrypt saved cookies.
    ignoreDefaultArgs: ['--password-store=basic', '--use-mock-keychain'],
    args: ['--disable-notifications'],
  })
  try {
    await run(context)
  } finally {
    await context.close()
  }
}

main().catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
