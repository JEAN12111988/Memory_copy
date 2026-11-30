# Memory_copy na placa DE0

O projeto usa a FPGA Cyclone III `EP3C16F484C6` da DE0 para copiar uma imagem de 512 bytes entre um cartão SD e uma flash SPI externa. O fluxo das três chaves está no [diagrama](docs/Project.png). SW0 busca a imagem no cartão, SW1 grava a flash e SW2 cria `IMAGE.BIN` no cartão a partir da flash quando o arquivo está ausente.

**Estado em bancada.** A compilação de 29/11/2026 gerou o [`.sof` atualizado](output_files/Memory_copy.sof) para a DE0. Na última tentativa registrada, o USB-Blaster identificou a FPGA e o Programmer encerrou com o erro `209014`. A configuração JTAG e os dois fluxos com cartão e flash reais ainda precisam ser confirmados. Veja o [diagnóstico de `CONF_DONE`](#erro-209014-no-quartus-programmer).

## Preparação da bancada

### Cartão SD

1. Use um cartão com volume FAT16 ou FAT32 e setores lógicos de 512 bytes. O leitor aceita um volume que começa no setor zero ou uma partição FAT compatível na primeira entrada da tabela MBR. Para bancada, prefira um cartão já preparado dessa forma. Faça backup antes de formatar um cartão que contenha dados.
2. Para copiar do cartão para a flash, coloque **`IMAGE.BIN`** na **raiz** do volume com **exatamente 512 bytes**. Para copiar da flash para o cartão, use um volume gravável com um cluster livre, espaço para uma entrada na raiz e sem `IMAGE.BIN`. O carregador usa a entrada curta FAT `IMAGE   BIN`. Arquivos com outro tamanho, imagens em subpastas e volumes exFAT ou GPT ficam fora do suporte.
3. Para o primeiro teste, use o [IMAGE.BIN do repositório](IMAGE.BIN). Ele contém duas repetições dos bytes `00` a `FF`. Esse padrão serve para conferir a transferência em bancada. O carregador atual aceita qualquer conteúdo binário de 512 bytes e usa o CRC do setor SD para verificar o transporte.
4. Insira o cartão antes de acionar SW0. Para carregar outro arquivo ou repetir após falha, coloque SW0 em `0` e acione a chave novamente.

No PowerShell, confira a cópia na unidade do cartão. Substitua `E:` pela letra correta.

```powershell
Get-Item -LiteralPath 'E:\IMAGE.BIN' | Select-Object Name, Length
Get-FileHash -LiteralPath 'E:\IMAGE.BIN' -Algorithm SHA256
```

O SHA-256 da imagem de teste distribuída é `110009DCEE21620B166F3ABFECB5EFF7A873BE729D1C2D53822E7ACC5F34EB9B`.

### Flash SPI externa

O RTL espera o ID JEDEC `EF4019` e a sequência de comandos usada pela Winbond W25Q256FV. Confira a marcação, a tensão e a pinagem do componente instalado. A flash paralela integrada da DE0 fica fora deste fluxo. Os sinais da flash externa saem pelo conector **GPIO 0, J4**. [Manual DE0, seções 4.5, 4.10 e 4.11](https://www.terasic.com.cn/attachment/archive/386/DE0_User_manual_v1.3.pdf) · [Datasheet W25Q256FV](https://media.digikey.com/pdf/Data%20Sheets/Winbond%20PDFs/W25Q256FV_Rev_F.pdf)

| Sinal no RTL | Direção na FPGA | Pino FPGA | Pino J4 | Ligação na flash |
|---|---|---|---|---|
| `CS` | Saída | `AB16` | 2 | `/CS`, ativo em nível baixo |
| `CLK` | Saída | `AA16` | 4 | Clock SPI |
| `MOSI` | Saída | `AA15` | 5 | `DI/IO0` |
| `MISO` | Entrada | `AB15` | 6 | `DO/IO1` |
| Alimentação de 3,3 V | — | — | 29 | VCC da flash de 3,3 V |
| Terra | — | — | 12 ou 30 | GND comum |

Faça as ligações com a bancada desligada. Confira a orientação do J4 e mantenha `/WP` e `/HOLD` ou `/RESET` nos níveis inativos conforme o encapsulamento. O projeto declara as interfaces SD e flash como `3.3-V LVTTL`, com padrão global `2.5 V` para sinais sem ajuste individual. [Atribuições Quartus](Memory_copy.qsf)

### Pinos do slot SD

| Sinal | Pino FPGA | Função em modo SPI |
|---|---|---|
| `SD_CLK` | `Y21` | Clock da FPGA para o cartão |
| `SD_CMD` | `Y22` | MOSI |
| `SD_DAT0` | `AA22` | MISO |
| `SD_DAT3` | `W21` | `/CS` |
| `SD_WP_N` | `W20` | Proteção contra gravação, ativa em nível baixo |

O clock principal `CLOCK_50` usa o pino `G21`. O projeto consulta `SD_WP_N` antes da cópia e antes de cada gravação de setor. [Atribuições Quartus](Memory_copy.qsf) · [Manual DE0, seção 4.10](https://www.terasic.com.cn/attachment/archive/386/DE0_User_manual_v1.3.pdf)

## Chaves e LEDs

| Chave | Pino FPGA | Operação |
|---|---|---|
| `SW0` | `J6` | Inicializa o cartão e procura `IMAGE.BIN` na raiz. |
| `SW1` | `H5` | Com a imagem na RAM, identifica, apaga e grava a flash e verifica os 512 bytes relidos. |
| `SW2` | `H6` | Com a ausência de `IMAGE.BIN` confirmada por SW0, identifica e lê a flash, cria o arquivo no cartão e verifica o arquivo relido. |

Cada chave gera um pedido na transição de `0` para `1`. Para repetir, volte a `0` e suba novamente. O circuito sincroniza as entradas, mas ainda não filtra o rebote mecânico. Pedidos durante uma operação ou subidas simultâneas no mesmo ciclo são descartados. Uma chave mantida em `1` pode gerar um pedido quando a FPGA inicializa. [Integração e chaves](top.v) · [Controlador da flash](flash_controller.v)

| LED na placa | Sinal RTL | Pino FPGA | Indicação |
|---|---|---|---|
| LEDG0 | `LEDG_0` | `J1` | Imagem de 512 bytes pronta na RAM. Pisca em caso de erro na busca de SW0. Se o volume foi lido e o arquivo está ausente, fica apagado. |
| LEDG1 | `LEDG_1` | `J2` | JEDEC confirmado no fluxo de SW1. |
| LEDG2 | `LEDG_2` | `J3` | Apagamento da flash confirmado pelo status. |
| LEDG3 | `LEDG_3` | `H1` | Programação das duas páginas concluída. |
| LEDG4 | `LEDG_4` | `F2` | Aceso fixo após verificar os 512 bytes da flash. Pisca a 2 Hz em caso de falha no fluxo de SW1. |
| LEDG5 | `LEDG_5` | `E1` | JEDEC confirmado no fluxo de SW2. |
| LEDG6 | `LEDG_6` | `C1` | Os 512 bytes da flash estão na RAM. |
| LEDG7 | `LEDG_7` | `C2` | Aceso fixo após criar e reler `IMAGE.BIN`. Pisca a 2 Hz em caso de falha no fluxo de SW2. |

## Configurar a FPGA via JTAG

1. Com a DE0 desligada, insira o cartão preparado, conecte a flash externa, coloque a chave física **RUN/PROG** em **RUN** e deixe as chaves do projeto `SW0`, `SW1` e `SW2` em `0`.
2. Conecte o cabo ao USB-Blaster da DE0 e ligue a placa pela fonte.
3. No **Quartus Programmer**, selecione o USB-Blaster em **Hardware Setup** e **JTAG** em **Mode**. Adicione [Memory_copy.sof](output_files/Memory_copy.sof), marque **Program/Configure** e clique em **Start**.
4. Aguarde **100%** antes de acionar as chaves do projeto. O `.sof` configura a FPGA em memória volátil. A [configuração permanente na EPCS4](#gravação-permanente-na-de0) usa um `.pof` gerado a partir dele. [Manual da DE0, seção 4.1](https://www.terasic.com.cn/attachment/archive/386/DE0_User_manual_v1.3.pdf)

## Como operar

1. Com a FPGA configurada, acione **SW0** e retorne a chave a `0`. **LEDG0** aceso confirma que a imagem foi carregada. Se a busca confirmar a ausência de `IMAGE.BIN`, o LED fica apagado e SW2 é liberada.
2. Para **cartão → flash**, com **LEDG0** aceso acione **SW1**. Essa operação **apaga toda a flash externa** antes de programar as duas páginas. Aguarde **LEDG4** fixo. Para uma conferência independente, compare o arquivo com a leitura dos endereços `0x00000000` a `0x000001FF` em um programador externo.
3. Para **flash → cartão**, use um cartão gravável sem `IMAGE.BIN`. Após a busca por **SW0**, acione **SW2**. Durante a busca, pedidos são descartados. **LEDG5** indica que SW2 foi aceita e o JEDEC foi confirmado. Aguarde **LEDG7** fixo antes de retirar o cartão. LEDG0 também acende após a releitura do novo arquivo.

## Gravação permanente na DE0

A DE0 carrega a configuração da Cyclone III da memória EPCS4 toda vez que liga. Essa memória guarda o projeto da FPGA. A flash SPI externa no J4 guarda os dados copiados do `IMAGE.BIN`. A opção JTAG com `.sof` é útil para testes temporários. [Manual da DE0, seção 4.1](https://www.terasic.com.cn/attachment/archive/386/DE0_User_manual_v1.3.pdf)

O `.pof` disponível em `output_files/` é de 22/11/2026. Para instalar a versão atual na EPCS4, gere um novo `.pof` a partir do `.sof` atualizado.

### Gerar o arquivo de configuração

1. Compile o projeto e abra **File → Convert Programming Files** no Quartus II 13.1.
2. Selecione **Programmer Object File (.pof)** em **Programming file type**, **EPCS4** em **Configuration device** e **Active Serial** em **Mode**.
3. Em **Input files to convert**, selecione **SOF Data**, clique em **Add File** e adicione o [Memory_copy.sof](output_files/Memory_copy.sof) da compilação.
4. Defina a saída como `output_files/Memory_copy.pof` e clique em **Generate**. [Manual do Quartus II 13.1](https://cdrdv2-public.intel.com/653796/quartusii_handbook_archive_131.pdf)

### Gravar, testar e atualizar

1. Ligue a DE0, conecte o cabo ao USB-Blaster e coloque a chave física **RUN/PROG** em **PROG**.
2. Em **Tools → Programmer**, selecione **USB-Blaster** em **Hardware Setup** e **Active Serial Programming** em **Mode**.
3. Clique em **Add File**, abra `Memory_copy.pof`, marque **Program/Configure** e **Verify**, e clique em **Start**.
4. Após o progresso chegar a **100%**, volte a chave para **RUN**. Insira o cartão SD preparado, deixe as chaves do projeto `SW0`, `SW1` e `SW2` em `0` e desligue e ligue a placa.
5. Acione **SW0** e siga o procedimento em [Como operar](#como-operar). [Manual da DE0, seção 4.1](https://www.terasic.com.cn/attachment/archive/386/DE0_User_manual_v1.3.pdf)

Para atualizar o projeto, recompile, gere um novo `.pof` a partir do `.sof` atualizado e repita a gravação. Isso substitui a configuração de inicialização anterior na EPCS4.

## Como o projeto funciona

### Cartão para RAM

`sd_reader.v` inicializa o cartão em SPI modo 0, MSB primeiro. Após o reset inicial, espera cerca de 1 ms e envia 80 pulsos com `CS` alto. A sequência é `CMD0`, `CMD8`, `CMD55/ACMD41` e `CMD58`. Cartões endereçados por byte também recebem `CMD16` para configurar blocos de 512 bytes. O clock durante a inicialização é de aproximadamente 397 kHz. Durante as leituras, é de 5 MHz.

Para cada setor lógico, o leitor envia `CMD17`, espera o token `0xFE`, entrega os 512 bytes com seus índices e compara o CRC-16 recebido com o calculado. Ele usa o número de setor diretamente em cartões com endereçamento por bloco e multiplica por 512 nos cartões com endereçamento por byte. [Leitor SPI do cartão](sd_reader.v)

`sd_image_loader.v` lê o setor de boot e, quando aplicável, a primeira partição MBR dos tipos `04`, `06`, `0E`, `0B` ou `0C`. Localiza a raiz pelas estruturas do volume, percorre o diretório fixo no FAT16 ou a cadeia de clusters da raiz no FAT32 e usa o cluster inicial do arquivo para ler um único setor de dados. Os bytes entram em uma RAM de 512 × 8 bits. A saída síncrona da RAM alimenta a gravação nos dois sentidos. [Carregador FAT e RAM](sd_image_loader.v)

### RAM para flash

`SPI.v` usa modo 0 e envia o bit mais significativo primeiro. O clock é de 1 MHz com entrada de 50 MHz. O módulo espera 10 ms antes de **cada** transação e mantém `CS` baixo do primeiro ao último bit do comando, incluindo o endereço e os dados de uma página.

| Etapa | Comandos e condição |
|---|---|
| Identificação | `9F` seguido dos clocks para receber os 24 bits do JEDEC. Os fluxos de SW1 e SW2 avançam quando recebem `EF4019`. |
| Apagamento | `06` habilita escrita, `05` confirma `WEL=1` com `BUSY=0` e `C7` apaga o chip inteiro. As consultas `05` devem observar `BUSY=1` e, em seguida, `BUSY=0` com `WEL=0`. |
| Modo de endereçamento | `B7` seleciona endereços de quatro bytes. `15` lê o registrador de status 3 e confirma o bit `ADS` antes de prosseguir. A flash permanece no modo de quatro bytes ao fim. |
| Programação de cada página | `06`, consulta `05` para confirmar `WEL=1` e `BUSY=0`, e `02` seguido de endereço de 32 bits e 256 bytes. A primeira página começa em `0x00000000` e a segunda em `0x00000100`. |
| Consulta após a página | `05` até `BUSY=0` e `WEL=0`. O controlador encerra com falha se a página continuar ocupada após 100 consultas, cerca de 1 s. |
| Verificação | `03` com endereços de 32 bits em `0x00000000` e `0x00000100`. Compara os bytes e o CRC-16/XMODEM com a imagem na RAM. Uma divergência dispara mais uma tentativa desde o apagamento. |

A RAM é endereçada antes do próximo bit do SPI para manter a transferência contínua. O comando de página, os quatro bytes de endereço e os 256 bytes de dados ocupam 2.088 pulsos de clock por página. A consulta de status acompanha o término das operações. [Controlador da flash](flash_controller.v) · [Mestre SPI da flash](SPI.v) · [Datasheet Winbond](https://media.digikey.com/pdf/Data%20Sheets/Winbond%20PDFs/W25Q256FV_Rev_F.pdf)

### Flash para cartão

SW2 lê as duas primeiras páginas com `03`. O carregador busca novamente na raiz antes de criar o arquivo. Com um cluster livre e uma entrada disponível, grava os dados, atualiza a FAT e publica a entrada de diretório por último. Em FAT32 com espelhamento desativado, atualiza a FAT ativa. Em FAT32 com FSInfo válido, invalida as dicas de espaço livre para que sejam recalculadas.

Cada gravação usa `CMD24` com CRC-16 e `CMD13` para conferir o status. Antes de acender LEDG7, o FPGA busca `IMAGE.BIN` novamente e compara os 512 bytes relidos. Uma interrupção entre as escritas de metadados pode exigir reparo do volume. O conteúdo exportado são os 512 bytes brutos, inclusive `FF` se a região da flash estiver apagada. [Leitor SPI do cartão](sd_reader.v) · [Carregador FAT e RAM](sd_image_loader.v)

## Compilação e simulação

Abra [Memory_copy.qpf](Memory_copy.qpf) no Quartus II 13.1 e selecione **Processing → Start Compilation**, ou execute na raiz do projeto.

```powershell
& 'C:\altera\13.1\quartus\bin64\quartus_sh.exe' --flow compile Memory_copy
```

O módulo de topo é `top`. A compilação no Quartus II 13.1 gerou o `.sof` com 0 erros e 23 avisos. O projeto usa 36% dos elementos lógicos e 6% da memória. A restrição de 50 MHz está no RTL, e o TimeQuest reportou margens internas mínimas de 5,575 ns para setup e 0,122 ns para hold. A temporização externa permanece pendente. [Relatório do fluxo](output_files/Memory_copy.flow.rpt) · [Fitter](output_files/Memory_copy.fit.summary) · [TimeQuest](output_files/Memory_copy.sta.summary)

| Testbench | O que verifica |
|---|---|
| [top_tb.v](top_tb.v) | Chaves e LEDs, comandos da flash nos dois fluxos, erros de status, duas páginas, releitura, repetição após divergência e proteção de escrita do cartão. |
| [sd_reader_tb.v](sd_reader_tb.v) | Inicialização SD, endereçamento por byte e por bloco, leitura e escrita de setor, CRC e erros de gravação. |
| [sd_image_loader_tb.v](sd_image_loader_tb.v) | Busca e criação de arquivo em FAT16 e FAT32, atualização de metadados, releitura e falhas de leitura e gravação. |

Para rodar as variantes com Icarus Verilog e `vvp` no PowerShell, execute na raiz.

```powershell
function Test-Rtl {
    param([string]$Top, [string[]]$Options, [string[]]$Sources)
    $simulation = Join-Path $env:TEMP "Memory_copy_$Top.vvp"
    iverilog -g2005 -s $Top -o $simulation @Options @Sources
    if ($LASTEXITCODE -ne 0) { throw "Falha ao compilar $Top" }
    vvp $simulation
    if ($LASTEXITCODE -ne 0) { throw "Falha ao simular $Top" }
}

$topSources = 'SPI.v','flash_controller.v','sd_reader.v','sd_image_loader.v','sd_flash_workflow.v','led_blink.v','top.v','top_tb.v'
foreach ($byte in -1,0,255,256,511) {
    Test-Rtl -Top top_tb -Options "-Ptop_tb.CORRUPT_BYTE=$byte" -Sources $topSources
}
Test-Rtl -Top top_tb -Options '-Ptop_tb.CORRUPT_BYTE=511','-Ptop_tb.RETRY_RECOVERS=1' -Sources $topSources
foreach ($fault in 1..7) {
    Test-Rtl -Top top_tb -Options "-Ptop_tb.PROGRAM_FAULT=$fault" -Sources $topSources
}
foreach ($backup in 1..4) {
    Test-Rtl -Top top_tb -Options "-Ptop_tb.BACKUP_TEST=$backup" -Sources $topSources
}
foreach ($ccs in 0,1) {
    Test-Rtl -Top sd_reader_tb -Options "-Psd_reader_tb.BLOCK_ADDRESSING=$ccs" -Sources sd_reader.v,sd_reader_tb.v
}
foreach ($fat in 0,1) {
    foreach ($failed in 0,1) {
        Test-Rtl -Top sd_image_loader_tb -Options "-Psd_image_loader_tb.FAT32=$fat","-Psd_image_loader_tb.IMAGE_READ_ERROR=$failed" -Sources sd_image_loader.v,sd_image_loader_tb.v
    }
    foreach ($backup in 1..(6 + $fat)) {
        Test-Rtl -Top sd_image_loader_tb -Options "-Psd_image_loader_tb.FAT32=$fat","-Psd_image_loader_tb.BACKUP_TEST=$backup" -Sources sd_image_loader.v,sd_image_loader_tb.v
    }
}
```

Com ModelSim-Altera, `vsim -c -do run_jedec.do` roda o teste de topo. O relatório NativeLink existente registra falha ao localizar o executável. Configure seu caminho em **Tools → Options → EDA Tool Options** para usar NativeLink. [Script ModelSim](run_jedec.do) · [Relatório NativeLink](Memory_copy_nativelink_simulation.rpt)

## Diagnóstico em bancada

### Erro 209014 no Quartus Programmer

Na tentativa de 29/11/2026, o Programmer leu o ID JTAG `0x020F20DD` e relatou `CONF_DONE pin failed to go high in device 1`. A leitura do ID confirma a detecção da FPGA na cadeia JTAG. O erro indica que a configuração da FPGA ficou incompleta, antes de o projeto processar SW0, SW1 ou SW2. O Assembler gerou o `.sof` para o dispositivo esperado. A causa da falha na placa ainda está em aberto. [Diagnóstico de configuração da Altera](https://www.altera.com/developers/configuration/debug) · [Relatório do Assembler](output_files/Memory_copy.asm.rpt)

1. Confira a alimentação e a posição **RUN** da chave física **RUN/PROG**. Pare a aquisição do SignalTap e repita a [configuração via JTAG](#configurar-a-fpga-via-jtag) com o `.sof` mais recente.
2. Se o erro voltar, carregue um `.sof` que já funcionou nessa DE0, com o mesmo cabo e a mesma fonte. Se os dois falharem, investigue a alimentação, o cabo USB e o circuito de configuração. Se apenas o atual falhar, use uma compilação de teste com o SignalTap desabilitado para isolar essa diferença.

### SignalTap II

O [`stp2.stp`](stp2.stp) já monitora `CS`, `CLK`, `MOSI` e `MISO` da flash. O gatilho salvo é a borda de descida de `CS`. Depois que o Programmer chegar a 100%, arme a captura e acione SW1 ou SW2 conforme o estado do cartão. As 4.096 amostras a 50 MHz cobrem cerca de 82 µs. Como o controlador SPI espera 10 ms antes de cada transação, essa janela mostra apenas um comando e não cobre uma página inteira.

Para observar o cartão durante SW0 ou SW2, adicione `SD_DAT3` (`CS`), `SD_CLK`, `SD_CMD` (MOSI) e `SD_DAT0` (MISO). Ao alterar as sondas, salve o `.stp`, recompile e carregue o `.sof` correspondente.

### Diagnóstico após a configuração

| Sintoma | O que conferir |
|---|---|
| LEDG0 pisca após SW0 | Confira o nome, o tamanho, o formato do volume e o encaixe. No SignalTap, observe `sd_ready`, `sd_read_start`, `sd_sector`, `sd_done` e `sd_error`. |
| LEDG4 pisca após SW1 | Confira em que estágio a sequência parou pelos LEDs 1 a 3. No SPI, verifique `EF 40 19` em resposta a `9F`, `BUSY` e `WEL` em `05`, `ADS` em `15`, os quadros `02` e a releitura `03`. |
| SW2 parece ignorada | Aguarde o fim da busca de SW0. O SignalTap pode mostrar `image_missing` para confirmar que o volume está pronto e sem `IMAGE.BIN`. Acione SW2 novamente com uma transição de `0` para `1`. |
| LEDG7 pisca após SW2 | Confira a trava do SD, a disponibilidade de espaço e os LEDs 5 e 6 para localizar a etapa. Se ambos acenderam, observe `sd_write_start`, `sd_done` e `sd_error`. |

## O que falta

1. **Validar a bancada e os sinais.** Conferir os dois fluxos com a flash e o cartão reais. Validar a interface de 3,3 V em `MISO`, `SD_DAT0` e `SD_WP_N`.
2. **Fechar a temporização externa.** Restringir os tempos de I/O conforme a placa, a flash e o cartão.
3. **Diagnosticar falhas no próprio FPGA.** Distinguir as causas de erro e recuperar após operação parcial ou falha do cartão.
4. **Definir o formato e o destino do firmware final.** A versão atual copia um setor fixo para o início da flash e apaga o chip todo. Para arquivos maiores, implementar leitura de vários setores e de cadeias FAT do arquivo, paginação, proteção de faixa e confirmação de integridade da imagem. Se outro equipamento acessar a flash depois da cópia, definir o modo de endereçamento esperado por ele e a política de restauração.
5. **Ampliar a cobertura e os controles.** Simular os dois caminhos ponta a ponta no mesmo testbench e adicionar debounce nas chaves.

## Arquivos do projeto

| Arquivo ou pasta | Papel |
|---|---|
| `Memory_copy.qpf`, `Memory_copy.qsf` | Revisão, dispositivo, módulo de topo, fontes e pinos. |
| `top.v`, `flash_controller.v`, `SPI.v` | Integração, fluxo de operações e transporte SPI da flash. |
| `sd_reader.v`, `sd_image_loader.v`, `IMAGE.BIN` | Leitura e escrita de setores, gerenciador FAT e imagem binária de teste. |
| `botao_led.v`, `led_blik.v` | Experimentos fora da hierarquia ativa. O primeiro liga SW0 ao LEDG0 e o segundo pisca LEDG0 a 2 Hz com duty cycle de 50%. |
| `*_tb.v`, `run_jedec.do`, `modelsim.ini` | Testbenches RTL, script e configuração do simulador. |
| `output_files/` | Relatórios, pinagem, configuração JTAG `.cdf` e programação `.sof`. O CDF atual tem um caminho absoluto para o checkout local. |
| `db/`, `incremental_db/`, `simulation/modelsim/`, `jedec_sim_work/` | Artefatos gerados pelo Quartus e pelo simulador. |
| `docs/DE0_Release.pdf` | Referência de hardware disponível no projeto. |
| `AGENTS.md`, `JEDEC_README.md` | Orientações de manutenção e referência para este guia. |
| `Memory_copy.qws`, `Memory_copy_description.txt`, `transcript`, `*.bak` | Estado local do Quartus, arquivo de descrição, log do simulador e cópias de backup. |
