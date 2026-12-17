# Emulador de impressora POS

Aplicativo desktop e web que se comporta como uma ou várias impressoras térmicas ESC/POS e mostra cada comanda na tela. Serve para testar a impressão do seu PDV sem gastar papel e sem ter a impressora.

- Bobinas de 58 e 80 mm. Trocar o tamanho redesenha as comandas já recebidas.
- Várias impressoras ao mesmo tempo (caixa, cozinha, bar), cada uma com sua porta. Marque até 3 na lista para ver as comandas lado a lado.
- Entrada por rede, API HTTP, texto digitado ou fila de impressão do sistema.

| | Desktop | Web |
|---|---|---|
| Onde as impressoras rodam | No próprio aplicativo | No servidor `bin/server.dart` |
| Quem vê as comandas | Quem está no computador | Qualquer navegador da rede, com o token |
| Envio por HTTP | Sem senha | Exige o token |
| Porta 9100 | Aberta para a rede | Só no computador do servidor, por padrão |

Use um de cada vez: os dois ocupam as mesmas portas.

## Executar a versão web

É preciso ter o [Flutter](https://docs.flutter.dev/get-started/install) na máquina que será o servidor. Quem só acessa a página não instala nada.

```sh
flutter pub get
flutter build web --no-web-resources-cdn
dart run bin/server.dart
```

Rode os comandos na pasta do projeto. O servidor mostra o endereço e o **token de acesso**. Abra `http://IP-DO-SERVIDOR:8080` e informe o token; o navegador o guarda para as próximas visitas.

Para desenvolver com hot reload, deixe o servidor rodando e execute a configuração **Web (servidor local)** do VS Code, ou:

```sh
flutter run -d chrome --dart-define=SERVER=ws://localhost:8080/ws
```

Sem o `SERVER`, a página aberta pelo `flutter run` procura o servidor na porta dela e mostra "Sem conexão com o servidor".

### Configuração e token

Na primeira execução é criado o arquivo `pos_printer.json`:

| Campo | Função | Padrão |
|---|---|---|
| `token` | Senha para enviar comandas e abrir a página. Mínimo de 16 caracteres | Aleatório |
| `httpPort` | Porta da página e da API | 8080 |
| `tcpAddress` | Quem acessa as portas das impressoras. `0.0.0.0` libera para a rede | `127.0.0.1` |
| `printers` | Impressoras cadastradas, alteradas pela página | Caixa, 9100, 80 mm |

Pare o servidor antes de editar o arquivo. Para trocar o token, altere o campo e inicie de novo: o token antigo deixa de valer.

- O protocolo da porta 9100 não tem senha. Com `tcpAddress` em `0.0.0.0`, qualquer máquina da rede imprime sem o token.
- Quem tem o token pode enviar, ver e apagar comandas e alterar impressoras.
- O token trafega sem criptografia. Fora de uma rede confiável, coloque o servidor atrás de um proxy com HTTPS que aceite WebSocket.

## Executar o desktop

É preciso ter o [Flutter](https://docs.flutter.dev/get-started/install). No Linux, instale também as ferramentas de build:

```sh
sudo apt install clang cmake ninja-build g++ pkg-config libgtk-3-dev
```

Depois:

```sh
flutter pub get
flutter run -d linux      # ou: flutter run -d windows
flutter build linux       # gera o aplicativo em build/linux/
```

Na primeira execução já existe a impressora "Caixa", na porta 9100, com bobina de 80 mm.

Se aparecer "Porta 9100 indisponível" ao executar pelo VS Code, é o DevTools do Flutter usando essa porta. O arquivo `.vscode/settings.json` o move para a 9200; reinicie o VS Code se a mudança não fizer efeito. Em outro editor, ou para ver quem ocupa a porta: `ss -ltnp | grep 9100`.

## Baixar uma versão pronta

Na página **Releases** do repositório há um pacote para cada sistema:

| Sistema | Arquivo | Como abrir |
|---|---|---|
| Linux | `pos-printer-emulator-X.Y.Z-linux-x64.tar.gz` | Descompacte e rode `pos-printer-emulator/pos_printer_emulator`. Precisa do GTK 3, já presente no Ubuntu e no Fedora com interface gráfica |
| Windows | `pos-printer-emulator-X.Y.Z-windows-x64.zip` | Descompacte e abra `pos-printer-emulator\pos_printer_emulator.exe` |

### Atualizações obrigatórias

Ao abrir, e depois a cada 6 horas, o emulador consulta a última versão publicada. Se houver uma mais nova, a tela é trocada por um aviso com o link de download e as impressoras param de receber comandas até você instalar a nova versão.

- Sem internet, ou se o GitHub não responder, o emulador continua funcionando.
- Só os pacotes do pipeline fazem essa consulta. Rodando com `flutter run`, ou compilado na sua máquina, ele nunca trava.
- A versão web não faz essa consulta.

## Enviar comandas

### Pela rede

Na versão web, isto só funciona no próprio servidor, a menos que você mude `tcpAddress`.

Configure o seu sistema como se fosse uma impressora de rede: o IP do computador com o emulador e a porta da impressora. Para testar no terminal:

```sh
printf '\x1b@\x1ba\x01COMANDA 12\n\x1dV\x00' | nc -N 127.0.0.1 9100
```

A comanda aparece quando a conexão fecha ou após 1 segundo sem novos dados. Cada corte de papel inicia uma nova comanda.

### Pela API HTTP

`POST http://IP:8080/print/{porta da impressora}`

| `Content-Type` | Corpo |
|---|---|
| `text/plain` | Texto em UTF-8 |
| `application/octet-stream` | Bytes ESC/POS |

```sh
curl -H 'Authorization: Bearer SEU_TOKEN' -H 'Content-Type: text/plain' --data-binary 'Mesa 5: 2x Café' http://127.0.0.1:8080/print/9100
```

De um sistema que roda no navegador:

```js
await fetch('http://IP:8080/print/9100', {
  method: 'POST',
  headers: {
    Authorization: `Bearer ${token}`,
    'Content-Type': 'application/octet-stream',
  },
  body: bytes, // Uint8Array com ESC/POS
});
```

O cabeçalho `Authorization` é obrigatório na versão web e ignorado no desktop. A chamada pelo navegador só funciona na versão web. Se a página do seu sistema usa HTTPS, o navegador pode bloquear a chamada para um endereço HTTP.

| Resposta | Significado |
|---|---|
| 200 | Recebida |
| 401 | Token ausente ou errado |
| 404 | Não há impressora com essa porta |
| 405 | O método não é POST |
| 413 | Passou de 16 MB |
| 415 | `Content-Type` não aceito |

### Pela tela

Use o botão **Digitar texto**.

### Como impressora do sistema

**Linux (CUPS)**

```sh
sudo lpadmin -p Emulador -E -v socket://127.0.0.1:9100 -m raw
lp -d Emulador arquivo.txt
```

Para remover: `sudo lpadmin -x Emulador`.

**Windows:** adicione uma impressora local com uma porta TCP/IP padrão apontando para `127.0.0.1`, porta 9100 e protocolo RAW. Use o driver "Generic / Text Only".

Essas filas repassam os bytes sem converter. Para imprimir PDF ou páginas do navegador, instale o driver ESC/POS do fabricante da impressora e aponte-o para a mesma porta.

### Por Bluetooth (Linux)

Funciona com apps que imprimem por Bluetooth clássico, como porta serial (SPP), o modo mais comum em impressoras térmicas portáteis. Apps que usam Bluetooth Low Energy (BLE) não são atendidos.

O script `scripts/bluetooth_bridge.py` anuncia o computador como uma porta serial Bluetooth e repassa o que chega para a porta de uma impressora do emulador, inclusive as respostas de status. Ele não precisa de `sudo`. Requer Python 3 com os pacotes `python3-dbus` e `python3-gi`, que já vêm no Ubuntu.

```
celular --Bluetooth--> bluetooth_bridge.py --> 127.0.0.1:9100 --> emulador
```

**Primeira vez**

1. Abra o emulador, desktop ou servidor web, com a impressora na porta 9100.
2. Inicie o script e deixe-o rodando:

   ```sh
   python3 scripts/bluetooth_bridge.py
   ```

   Ele deve mostrar `Porta serial Bluetooth "Emulador POS" anunciada`.
3. No computador, abra **Configurações > Bluetooth**. Enquanto essa tela está aberta, o computador fica visível para outros aparelhos.
4. No celular, abra **Configurações > Bluetooth > Parear novo dispositivo**, escolha o computador (no Linux, o nome aparece em `bluetoothctl show`) e confirme o código nos dois aparelhos.
5. No app, adicione a impressora escolhendo o computador na lista e imprima.

Quando o app conecta, o script mostra `Celular XX:XX:...: conectado` e a comanda aparece no emulador. Se o app mantém a conexão aberta, a comanda aparece 1 segundo depois do último envio.

**Nas próximas vezes:** basta abrir o emulador e rodar o script. O pareamento fica salvo.

**Opções**

| Opção | Uso |
|---|---|
| `--porta 9101` | Envia para outra impressora do emulador |
| `--host 192.168.0.10` | Emulador em outro computador. No servidor web, mude também `tcpAddress` |
| `--nome "Cozinha"` | Nome do serviço anunciado |
| `--canal 22` | Fixa o canal Bluetooth. Sem ele, o sistema escolhe um livre |

Só uma impressora do emulador recebe por Bluetooth de cada vez, porque o celular conecta ao primeiro serviço de porta serial que encontra no computador.

**Problemas**

| Sintoma | Causa e solução |
|---|---|
| O computador não aparece no app | O app só lista aparelhos já pareados. Pareie primeiro nas configurações do celular |
| O app diz que não conseguiu conectar | O script não está rodando. Se estava rodando, o celular pode ter guardado a lista de serviços de antes: desfaça o pareamento e pareie de novo com o script aberto |
| O script mostra `emulador fora do ar` | Abra o emulador ou confira a porta em `--porta` |
| O script mostra `não anunciou a porta serial` | Veja o motivo em `journalctl -u bluetooth -n 5`. Com `--canal`, o canal pode estar ocupado: tire a opção |

No Windows, o equivalente é uma porta COM de entrada nas configurações de Bluetooth, mais um programa que repasse da porta COM para a porta TCP. Isso não foi testado.

## Tamanhos

| Bobina | Área de impressão | Colunas na fonte A | Colunas na fonte B |
|---|---|---|---|
| 58 mm | 384 pontos (48 mm) | 32 | 42 |
| 80 mm | 576 pontos (72 mm) | 48 | 64 |

## Comandos ESC/POS

| Grupo | Comandos |
|---|---|
| Texto | `ESC @`, `ESC !`, `ESC E`, `ESC G`, `ESC -`, `ESC M`, `ESC SP`, `GS !`, `GS B` |
| Posição | `ESC a`, `HT`, `ESC D`, `ESC $`, `ESC \`, `GS L`, `GS W` |
| Avanço e corte | `LF`, `ESC d`, `ESC J`, `ESC 2`, `ESC 3`, `GS V`, `ESC i`, `ESC m` |
| Acentos (`ESC t`) | 0 = CP437, 2 = CP850, 3 = CP860, 16 = CP1252, 19 = CP858 |
| Imagens | `GS v 0`, `ESC *`, `GS ( L`, `GS 8 L` |
| Códigos | `GS k` (UPC, EAN, CODE39, ITF, Codabar, CODE93, CODE128), `GS h`, `GS w`, `GS H`, `GS f`, QR por `GS ( k` |
| Status | `DLE EOT` e `GS r` sempre respondem "online, com papel" |

A abertura de gaveta e o bipe são aceitos sem efeito. Comandos não suportados são pulados e aparecem em um aviso vermelho abaixo da comanda.

### Acentos errados?

A impressora começa em CP437, como as reais. Se "ção" sair trocado, o sistema está enviando UTF-8 ou não selecionou a tabela com `ESC t`. Numa impressora física o erro seria parecido.

## Limitações

- As comandas ficam só em memória: as últimas 200 de cada impressora, até fechar o aplicativo ou o servidor. As impressoras cadastradas são salvas.
- Sem modo página, logos gravados na impressora (`FS p`), PDF417, status automático (`GS a`) e ESC/Bema.
- O desenho das letras não é idêntico ao da impressora. Colunas, tamanhos e posições seguem as medidas em pontos.
- No desktop, as portas aceitam conexões da rede local sem senha. Use em ambiente de desenvolvimento.

## Publicar uma versão

O GitHub Actions faz tudo a partir de uma tag `vX.Y.Z`:

```sh
git tag v1.2.0
git push origin v1.2.0
```

O pipeline [release.yml](.github/workflows/release.yml) roda os testes, gera os pacotes de Linux e Windows e cria a versão em **Releases**, com notas geradas a partir dos commits. Uma tag fora do formato `vX.Y.Z`, como `v1.2`, é recusada.

Assim que a versão é publicada, todos os emuladores em uso com versão mais antiga travam, até no meio do trabalho, dentro de 6 horas. Publique quando a versão estiver pronta para todos. Para testar antes, gere os pacotes sem publicar, rodando `flutter build` na sua máquina.

A cada push na `main` e em pull requests, o [ci.yml](.github/workflows/ci.yml) roda a análise e os testes.

## Desenvolvimento

```sh
flutter analyze
flutter test
cd scripts && python3 -m unittest test_bluetooth_bridge
```

| Arquivo | Conteúdo |
|---|---|
| `lib/escpos.dart` | Interpreta os bytes e calcula a posição de cada item |
| `lib/code_pages.dart` | Tabelas de caracteres |
| `lib/printer.dart` | Impressora, histórico e o contrato entre a tela e as impressoras |
| `lib/server.dart` | Portas TCP, API HTTP, token e WebSocket |
| `bin/server.dart` | Servidor da versão web, sem janela |
| `lib/remote.dart` | Conexão da página com o servidor |
| `lib/web_home.dart` | Tela de acesso da versão web |
| `scripts/bluetooth_bridge.py` | Ponte do Bluetooth para a porta TCP |
| `lib/receipt_view.dart` | Desenha a comanda |
| `lib/main.dart` | Telas e configuração salva |

Os testes comparam a comanda desenhada com as imagens em `test/goldens/`, geradas no Linux. Se mudar o desenho de propósito, rode `flutter test --update-goldens` e confira as imagens.

## Licença

MIT, veja [LICENSE](LICENSE). As licenças das fontes DejaVu Sans Mono e Barlow estão em `fonts/`.
